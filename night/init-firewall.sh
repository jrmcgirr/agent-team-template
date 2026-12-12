#!/usr/bin/env bash
# Default-deny egress. The agent user may talk only to the local DNS stub and the
# local egress proxy. The proxy user may resolve via 1.1.1.1 and 8.8.8.8 and open
# TCP 443. Nothing else leaves the container, including DNS to any other resolver.
#   init-firewall.sh            install the rules and verify them
#   init-firewall.sh --refresh  no-op (host allowlisting is per connection in the proxy)
set -euo pipefail

if [ "${1:-}" = "--refresh" ]; then
  echo "firewall: host allowlist is enforced by the egress proxy; nothing to refresh"
  exit 0
fi

agent_uid=$(id -u agent)
proxy_uid=$(id -u proxy)

iptables -F
iptables -X || true
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP

iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -d 127.0.0.1 -p udp --dport 53 -j ACCEPT
iptables -A OUTPUT -d 127.0.0.1 -p tcp --dport 53 -j ACCEPT
iptables -A OUTPUT -d 127.0.0.1 -p tcp --dport 8888 -j ACCEPT
iptables -A INPUT -i lo -p udp --dport 53 -j ACCEPT
iptables -A INPUT -i lo -p tcp --dport 53 -j ACCEPT
iptables -A INPUT -i lo -p tcp --dport 8888 -j ACCEPT

for resolver in 1.1.1.1 8.8.8.8; do
  iptables -A OUTPUT -m owner --uid-owner "$proxy_uid" -p udp -d "$resolver" --dport 53 -j ACCEPT
  iptables -A OUTPUT -m owner --uid-owner "$proxy_uid" -p tcp -d "$resolver" --dport 53 -j ACCEPT
done
iptables -A OUTPUT -m owner --uid-owner "$proxy_uid" -p tcp --dport 443 -j ACCEPT
iptables -A OUTPUT -j REJECT --reject-with icmp-admin-prohibited

if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -F || true
  ip6tables -P INPUT DROP || true
  ip6tables -P FORWARD DROP || true
  ip6tables -P OUTPUT DROP || true
fi

agent_curl() {
  setpriv --reuid="$agent_uid" --regid="$(id -g agent)" --init-groups --inh-caps=-all \
    env -i HOME=/home/agent PATH=/usr/bin:/bin \
      HTTPS_PROXY=http://127.0.0.1:8888 HTTP_PROXY=http://127.0.0.1:8888 \
      SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
      curl "$@"
}

if agent_curl -fsS --max-time 5 https://example.com -o /dev/null; then
  echo "ERROR: firewall check failed: example.com is reachable" >&2
  exit 1
fi
if ! agent_curl -fsS --max-time 15 https://api.github.com/zen -o /dev/null; then
  echo "ERROR: firewall check failed: api.github.com is blocked" >&2
  exit 1
fi
echo "firewall: on (agent uid $agent_uid via proxy only; dns resolvers 1.1.1.1 and 8.8.8.8 for the proxy user)"
