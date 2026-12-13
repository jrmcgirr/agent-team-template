#!/usr/bin/env bash
# Root entrypoint: hide secrets, start the DNS stub and credential proxy, then
# drop to the agent user with no capabilities.
#   (no args)     bootstrap identity, then the night loop
#   <command...>  run that command as the agent (preflight does not register)
#
# Defaults match the image. NIGHT_ROOT / NIGHT_RUN / NIGHT_PROXY_PORT let a
# local test point at a scratch tree without touching the system trust store.
set -euo pipefail

NIGHT_ROOT=${NIGHT_ROOT:-/opt/night}
NIGHT_RUN=${NIGHT_RUN:-/run/night}
NIGHT_AGENT_USER=${NIGHT_AGENT_USER:-agent}
NIGHT_PROXY_USER=${NIGHT_PROXY_USER:-proxy}
NIGHT_PROXY_PORT=${NIGHT_PROXY_PORT:-8888}
NIGHT_TRUST_SYSTEM_CA=${NIGHT_TRUST_SYSTEM_CA:-1}

secrets=$NIGHT_RUN/secrets
# 711 so the agent can see that a secret file exists (and the CLI gets a
# placeholder) without being able to read the secret itself. Files stay 600.
install -d -o "$NIGHT_PROXY_USER" -g "$NIGHT_PROXY_USER" -m 711 "$NIGHT_RUN" "$secrets"
install -d -o "$NIGHT_PROXY_USER" -g "$NIGHT_PROXY_USER" -m 700 "$NIGHT_RUN/certs"

write_secret() {
  local name=$1 value=$2
  [ -n "$value" ] || return 0
  printf '%s' "$value" >"$secrets/$name"
  chown "$NIGHT_PROXY_USER:$NIGHT_PROXY_USER" "$secrets/$name"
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
  chown "$NIGHT_PROXY_USER:$NIGHT_PROXY_USER" "$secrets/github_app.pem"
  chmod 600 "$secrets/github_app.pem"
fi
unset GH_TOKEN ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN OPENAI_API_KEY GEMINI_API_KEY \
  GOOGLE_API_KEY XAI_API_KEY GH_APP_PRIVATE_KEY_FILE

agent_allow=$NIGHT_RUN/allowlist
cat "$NIGHT_ROOT/allowlists/common.txt" >"$agent_allow"
agent_hosts=$NIGHT_ROOT/allowlists/${AGENT:-claude}.txt
if [ -f "$agent_hosts" ]; then
  cat "$agent_hosts" >>"$agent_allow"
fi
bash "$NIGHT_ROOT/write-dnsmasq.sh" "$agent_allow" "$NIGHT_RUN/dnsmasq.conf"

if [ "${NIGHT_FIREWALL:-on}" = "off" ]; then
  echo "WARNING: firewall disabled (NIGHT_FIREWALL=off). Secrets stay in the proxy, but egress is not filtered." >&2
else
  printf '%s\n' "nameserver 127.0.0.1" > /etc/resolv.conf
  dnsmasq -C "$NIGHT_RUN/dnsmasq.conf" -u "$NIGHT_PROXY_USER" -k >/tmp/dnsmasq.log 2>&1 &
fi

ca_crt=$NIGHT_RUN/ca.crt
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$NIGHT_RUN/certs/ca.key" -out "$ca_crt" -days 2 \
  -subj "/CN=night-egress-ca" >/dev/null 2>&1
chown "$NIGHT_PROXY_USER:$NIGHT_PROXY_USER" "$NIGHT_RUN/certs/ca.key"
chmod 600 "$NIGHT_RUN/certs/ca.key"
chmod 644 "$ca_crt"
if [ "$NIGHT_TRUST_SYSTEM_CA" = "1" ]; then
  cp "$ca_crt" /usr/local/share/ca-certificates/night-egress.crt
  update-ca-certificates >/dev/null
fi
export NODE_EXTRA_CA_CERTS=$ca_crt

https_only=()
if [ "${NIGHT_FIREWALL:-on}" != "off" ]; then
  https_only=(--https-only)
fi
# ${https_only[@]+...} stays safe when the array is empty (bash 3.2, set -u).
setsid setpriv --reuid="$NIGHT_PROXY_USER" --regid="$NIGHT_PROXY_USER" --init-groups --inh-caps=-all \
  env -i PATH=/usr/bin:/bin HOME="$NIGHT_RUN" REPO="${REPO:-}" \
  python3 "$NIGHT_ROOT/egress_proxy.py" \
  --listen "127.0.0.1:$NIGHT_PROXY_PORT" \
  --allow-file "$agent_allow" \
  --protected "$NIGHT_ROOT/trusted/scripts/protected-paths.txt" \
  --secrets "$secrets" \
  --ca-crt "$ca_crt" \
  --ca-key "$NIGHT_RUN/certs/ca.key" \
  --cert-dir "$NIGHT_RUN/certs" \
  --repo "${REPO:-}" \
  ${https_only[@]+"${https_only[@]}"} \
  >/tmp/egress-proxy.log 2>&1 < /dev/null &

ready=0
for _ in $(seq 1 50); do
  if curl -fsS --max-time 1 "http://127.0.0.1:$NIGHT_PROXY_PORT/health" >/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
[ "$ready" -eq 1 ] || { echo "ERROR: egress proxy did not start; see /tmp/egress-proxy.log" >&2; cat /tmp/egress-proxy.log >&2 || true; exit 1; }

if [ "${NIGHT_FIREWALL:-on}" != "off" ]; then
  bash "$NIGHT_ROOT/init-firewall.sh"
fi

export NIGHT_SECRETS_DIR=$secrets
export NODE_EXTRA_CA_CERTS=$ca_crt

if [ "$#" -eq 0 ]; then
  set -- bash "$NIGHT_ROOT/loop.sh"
fi

# exec cannot call a shell function, so the setpriv line is repeated.
case " $* " in
  *"preflight.sh"*)
    exec setpriv --reuid="$NIGHT_AGENT_USER" --regid="$NIGHT_AGENT_USER" --init-groups --inh-caps=-all --bounding-set=-all \
      bash "$NIGHT_ROOT/agent-env.sh" exec -- "$@"
    ;;
esac

if [ -z "${BEADHUB_API_KEY:-}" ]; then
  echo "ERROR: BEADHUB_API_KEY is empty; not starting without a BeadHub identity" >&2
  exit 1
fi
setpriv --reuid="$NIGHT_AGENT_USER" --regid="$NIGHT_AGENT_USER" --init-groups --inh-caps=-all --bounding-set=-all \
  env NIGHT_INCLUDE_BEADHUB_KEY=1 BEADHUB_API_KEY="$BEADHUB_API_KEY" \
  bash "$NIGHT_ROOT/agent-env.sh" exec -- bash "$NIGHT_ROOT/bootstrap.sh"
unset BEADHUB_API_KEY
exec setpriv --reuid="$NIGHT_AGENT_USER" --regid="$NIGHT_AGENT_USER" --init-groups --inh-caps=-all --bounding-set=-all \
  bash "$NIGHT_ROOT/agent-env.sh" exec -- "$@"
