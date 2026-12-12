#!/usr/bin/env bash
# Root entrypoint: hide secrets, start the DNS stub and credential proxy, then
# drop to the agent user with no capabilities.
#   (no args)     bootstrap identity, then the night loop
#   <command...>  run that command as the agent (preflight does not register)
set -euo pipefail

secrets=/run/night/secrets
install -d -o proxy -g proxy -m 700 "$secrets" /run/night/certs /run/night

write_secret() {
  local name=$1 value=$2
  [ -n "$value" ] || return 0
  printf '%s' "$value" >"$secrets/$name"
  chown proxy:proxy "$secrets/$name"
  chmod 600 "$secrets/$name"
}

if [ -n "${BEADHUB_API_KEY:-}" ]; then
  export NIGHT_BEADHUB_CONFIGURED=yes
else
  export NIGHT_BEADHUB_CONFIGURED=no
fi

write_secret github_token "${GH_TOKEN:-}"
write_secret anthropic_api_key "${ANTHROPIC_API_KEY:-}"
write_secret anthropic_oauth_token "${CLAUDE_CODE_OAUTH_TOKEN:-}"
write_secret openai_api_key "${OPENAI_API_KEY:-}"
write_secret gemini_api_key "${GEMINI_API_KEY:-${GOOGLE_API_KEY:-}}"
write_secret xai_api_key "${XAI_API_KEY:-}"
write_secret github_app_id "${GH_APP_ID:-}"
write_secret github_app_installation_id "${GH_APP_INSTALLATION_ID:-}"
if [ -n "${GH_APP_PRIVATE_KEY_FILE:-}" ] && [ -f "$GH_APP_PRIVATE_KEY_FILE" ]; then
  cp "$GH_APP_PRIVATE_KEY_FILE" "$secrets/github_app.pem"
  chown proxy:proxy "$secrets/github_app.pem"
  chmod 600 "$secrets/github_app.pem"
fi
unset GH_TOKEN ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN OPENAI_API_KEY GEMINI_API_KEY \
  GOOGLE_API_KEY XAI_API_KEY GH_APP_PRIVATE_KEY_FILE

agent_allow=/run/night/allowlist
cat /opt/night/allowlists/common.txt >"$agent_allow"
agent_hosts=/opt/night/allowlists/${AGENT:-claude}.txt
if [ -f "$agent_hosts" ]; then
  cat "$agent_hosts" >>"$agent_allow"
fi
/opt/night/write-dnsmasq.sh "$agent_allow" /run/night/dnsmasq.conf

if [ "${NIGHT_FIREWALL:-on}" = "off" ]; then
  echo "WARNING: firewall disabled (NIGHT_FIREWALL=off). Secrets stay in the proxy, but egress is not filtered." >&2
else
  printf '%s\n' "nameserver 127.0.0.1" > /etc/resolv.conf
  dnsmasq -C /run/night/dnsmasq.conf -u proxy -k >/tmp/dnsmasq.log 2>&1 &
fi

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout /run/night/certs/ca.key -out /opt/night/ca.crt -days 2 \
  -subj "/CN=night-egress-ca" >/dev/null 2>&1
chown proxy:proxy /run/night/certs/ca.key
chmod 600 /run/night/certs/ca.key
chmod 644 /opt/night/ca.crt
cp /opt/night/ca.crt /usr/local/share/ca-certificates/night-egress.crt
update-ca-certificates >/dev/null

https_only=()
if [ "${NIGHT_FIREWALL:-on}" != "off" ]; then
  https_only=(--https-only)
fi
setsid setpriv --reuid=proxy --regid=proxy --init-groups --inh-caps=-all \
  env -i PATH=/usr/bin:/bin HOME=/run/night REPO="${REPO:-}" \
  python3 /opt/night/egress_proxy.py \
  --listen 127.0.0.1:8888 \
  --allow-file "$agent_allow" \
  --protected /opt/night/trusted/scripts/protected-paths.txt \
  --secrets "$secrets" \
  --ca-crt /opt/night/ca.crt \
  --ca-key /run/night/certs/ca.key \
  --cert-dir /run/night/certs \
  --repo "${REPO:-}" \
  "${https_only[@]}" \
  >/tmp/egress-proxy.log 2>&1 < /dev/null &

ready=0
for _ in $(seq 1 50); do
  if curl -fsS --max-time 1 http://127.0.0.1:8888/health >/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
[ "$ready" -eq 1 ] || { echo "ERROR: egress proxy did not start; see /tmp/egress-proxy.log" >&2; cat /tmp/egress-proxy.log >&2 || true; exit 1; }

if [ "${NIGHT_FIREWALL:-on}" != "off" ]; then
  /opt/night/init-firewall.sh
fi

if [ "$#" -eq 0 ]; then
  set -- bash /opt/night/loop.sh
fi

drop() {
  setpriv --reuid=agent --regid=agent --init-groups --inh-caps=-all --bounding-set=-all "$@"
}

case " $* " in
  *"preflight.sh"*)
    exec drop bash /opt/night/agent-env.sh exec -- "$@"
    ;;
esac

if [ -z "${BEADHUB_API_KEY:-}" ]; then
  echo "ERROR: BEADHUB_API_KEY is empty; not starting without a BeadHub identity" >&2
  exit 1
fi
drop env NIGHT_INCLUDE_BEADHUB_KEY=1 BEADHUB_API_KEY="$BEADHUB_API_KEY" \
  bash /opt/night/agent-env.sh exec -- bash /opt/night/bootstrap.sh
unset BEADHUB_API_KEY
exec drop bash /opt/night/agent-env.sh exec -- "$@"
