#!/usr/bin/env bash
# Write a dnsmasq config that forwards only allowlisted names to pinned resolvers.
# Other names are not forwarded, so DNS cannot be used as an open exfiltration channel.
#   night/write-dnsmasq.sh <allowlist> <output>
set -euo pipefail
allow=${1:?allowlist}
out=${2:?output}
{
  printf '%s\n' \
    "no-resolv" \
    "no-hosts" \
    "listen-address=127.0.0.1" \
    "bind-interfaces" \
    "port=53" \
    "domain-needed" \
    "bogus-priv"
  while IFS= read -r line || [ -n "$line" ]; do
    host=${line%%#*}
    host=${host//[[:space:]]/}
    [ -n "$host" ] || continue
    printf 'server=/%s/1.1.1.1\n' "$host"
    printf 'server=/%s/8.8.8.8\n' "$host"
  done <"$allow"
} >"$out"
