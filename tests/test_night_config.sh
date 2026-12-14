#!/usr/bin/env bash
# Night runtime/auth config: defaults, validation, computer ack, plan mounts, no secret echo.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
secret=super-secret-night
unset NIGHT_RUNTIME NIGHT_AUTH NIGHT_ACK_NO_SANDBOX ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN || true

out=$(NIGHT_CONFIG_FILE=$tmp/no-local NIGHT_ENV_FILE=$tmp/no-env bash night/config.sh show)
printf '%s\n' "$out" | grep -qx 'runtime=docker'
printf '%s\n' "$out" | grep -qx 'auth=api_key'

printf '%s\n' 'NIGHT_RUNTIME=podman' >"$tmp/bad-runtime"
if NIGHT_CONFIG_FILE=$tmp/bad-runtime NIGHT_ENV_FILE=$tmp/no-env bash night/config.sh show >"$tmp/out" 2>"$tmp/err"; then
  echo "ERROR: unknown runtime was accepted"
  exit 1
fi
grep -q "must be docker or computer" "$tmp/err"

printf '%s\n' 'NIGHT_RUNTIME=docker' 'NIGHT_AUTH=oauth' >"$tmp/bad-auth"
if NIGHT_CONFIG_FILE=$tmp/bad-auth NIGHT_ENV_FILE=$tmp/no-env bash night/config.sh show >"$tmp/out" 2>"$tmp/err"; then
  echo "ERROR: unknown auth was accepted"
  exit 1
fi
grep -q "must be plan or api_key" "$tmp/err"

printf '%s\n' 'NIGHT_RUNTIME=computer' 'NIGHT_AUTH=api_key' >"$tmp/computer"
if NIGHT_CONFIG_FILE=$tmp/computer NIGHT_ENV_FILE=$tmp/no-env bash night/config.sh show >"$tmp/out" 2>"$tmp/err"; then
  echo "ERROR: computer mode started without the sandbox acknowledgement"
  exit 1
fi
grep -q 'NIGHT_ACK_NO_SANDBOX=1' "$tmp/err"

printf '%s\n' 'NIGHT_RUNTIME=computer' 'NIGHT_AUTH=api_key' 'NIGHT_ACK_NO_SANDBOX=1' "ANTHROPIC_API_KEY=$secret" >"$tmp/computer-ok"
NIGHT_COMPUTER_DRY=1 NIGHT_CONFIG_FILE=$tmp/computer-ok NIGHT_ENV_FILE=$tmp/no-env \
  bash night/computer.sh >"$tmp/out" 2>"$tmp/err"
grep -q 'no filesystem sandbox' "$tmp/err"
grep -q 'computer mode acknowledged' "$tmp/out"
if grep -q "$secret" "$tmp/out" "$tmp/err"; then
  echo "ERROR: computer dry run echoed a secret"
  exit 1
fi

home=$tmp/home
mkdir -p "$home/.gemini" "$home/.ssh" "$home/Library/Keychains"
printf '%s\n' '{"creds":"not-printed"}' >"$home/.gemini/oauth_creds.json"
printf '%s\n' 'ssh-key' >"$home/.ssh/id_rsa"
printf '%s\n' 'keychain' >"$home/Library/Keychains/login.keychain-db"
printf '%s\n' 'NIGHT_RUNTIME=docker' 'NIGHT_AUTH=plan' 'AGENT=gemini' >"$tmp/plan"
mounts=$(NIGHT_CONFIG_FILE=$tmp/plan NIGHT_ENV_FILE=$tmp/no-env NIGHT_MOUNT_HOME=$home bash night/config.sh plan-mounts)
printf '%s\n' "$mounts" | grep -q ":/home/agent/.gemini/oauth_creds.json:ro"
if printf '%s\n' "$mounts" | grep -E -q '\.ssh|Keychains|Cookies'; then
  echo "ERROR: plan mount included a forbidden path"
  exit 1
fi
if [ "$(printf '%s\n' "$mounts" | grep -c '^-v$')" -ne 1 ]; then
  echo "ERROR: plan auth mounted more than one file"
  exit 1
fi

printf '%s\n' 'NIGHT_RUNTIME=docker' 'NIGHT_AUTH=plan' 'AGENT=gemini' "NIGHT_GEMINI_OAUTH=$home/.ssh/id_rsa" >"$tmp/bad-mount"
if NIGHT_CONFIG_FILE=$tmp/bad-mount NIGHT_ENV_FILE=$tmp/no-env NIGHT_MOUNT_HOME=$home \
  bash night/config.sh plan-mounts >"$tmp/out" 2>"$tmp/err"; then
  echo "ERROR: ssh path was mounted"
  exit 1
fi
grep -q 'refusing to mount an ssh path' "$tmp/err"

printf '%s\n' 'NIGHT_RUNTIME=docker' 'NIGHT_AUTH=plan' 'AGENT=claude' >"$tmp/claude-plan"
printf '%s\n' "CLAUDE_CODE_OAUTH_TOKEN=$secret" >"$tmp/claude-env"
show=$(NIGHT_CONFIG_FILE=$tmp/claude-plan NIGHT_ENV_FILE=$tmp/claude-env bash night/config.sh show)
if printf '%s\n' "$show" | grep -q "$secret"; then
  echo "ERROR: config show echoed a plan token"
  exit 1
fi
mounts=$(NIGHT_CONFIG_FILE=$tmp/claude-plan NIGHT_ENV_FILE=$tmp/claude-env NIGHT_MOUNT_HOME=$home bash night/config.sh plan-mounts || true)
if [ -n "$mounts" ]; then
  echo "ERROR: claude plan with CLAUDE_CODE_OAUTH_TOKEN mounted a file"
  exit 1
fi

printf '%s\n' 'NIGHT_RUNTIME=docker' 'NIGHT_AUTH=plan' 'AGENT=grok' >"$tmp/grok"
if NIGHT_CONFIG_FILE=$tmp/grok NIGHT_ENV_FILE=$tmp/no-env bash night/config.sh auth-ok >"$tmp/out" 2>"$tmp/err"; then
  echo "ERROR: grok plan login was accepted"
  exit 1
fi
grep -q 'no verified headless subscription login' "$tmp/err"

printf '%s\n' 'NIGHT_RUNTIME=docker' 'NIGHT_AUTH=plan' 'AGENT=aider' >"$tmp/aider"
if NIGHT_CONFIG_FILE=$tmp/aider NIGHT_ENV_FILE=$tmp/no-env bash night/config.sh auth-ok >"$tmp/out" 2>"$tmp/err"; then
  echo "ERROR: aider plan login was accepted"
  exit 1
fi
grep -q 'no subscription login' "$tmp/err"
echo "ok     night config"
