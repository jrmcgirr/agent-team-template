#!/usr/bin/env bash
# Load and check the per-person night config. Never prints secret values.
#   night/config.sh show
#   night/config.sh plan-mounts
#   night/config.sh auth-ok
set -euo pipefail

night_root() {
  cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd
}

night_config_file() {
  printf '%s\n' "${NIGHT_CONFIG_FILE:-$(night_root)/.agent-team/night.local.env}"
}

night_env_file() {
  printf '%s\n' "${NIGHT_ENV_FILE:-$(night_root)/night/night.env}"
}

# KEY=VALUE data only. The files are gitignored and must not be executed.
night_assign_file() {
  local file=$1 line key val
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|\#*) continue ;;
      [A-Z_][A-Z0-9_]*=*) ;;
      *) echo "ERROR: $file has a line that is not KEY=VALUE. It is not executed." >&2; exit 1 ;;
    esac
    key=${line%%=*}
    val=${line#*=}
    case "$key" in
      NIGHT_RUNTIME|NIGHT_AUTH|NIGHT_ACK_NO_SANDBOX|AGENT|NIGHT_GEMINI_OAUTH|NIGHT_CLAUDE_CREDENTIALS|NIGHT_CODEX_AUTH|REPO|GH_TOKEN|GH_APP_ID|GH_APP_INSTALLATION_ID|ANTHROPIC_API_KEY|CLAUDE_CODE_OAUTH_TOKEN|OPENAI_API_KEY|GEMINI_API_KEY|GOOGLE_API_KEY|XAI_API_KEY|BEADHUB_PROJECT|BEADHUB_API_KEY|BEADHUB_ALIAS|NIGHT_HOURS|SESSION_TIMEOUT|NIGHT_MAX_TURNS|NIGHT_MAX_BUDGET_USD|NIGHT_ALERT_ALIAS|NIGHT_BEADHUB_CONFIGURED)
        printf -v "$key" '%s' "$val"
        export "${key?}"
        ;;
      *)
        echo "ERROR: $file sets $key, which is not an allowed night setting" >&2
        exit 1
        ;;
    esac
  done <"$file"
}

night_load_config() {
  local env_file config_file
  env_file=$(night_env_file)
  config_file=$(night_config_file)
  night_assign_file "$env_file"
  night_assign_file "$config_file"
  NIGHT_RUNTIME=${NIGHT_RUNTIME:-docker}
  NIGHT_AUTH=${NIGHT_AUTH:-api_key}
  AGENT=${AGENT:-claude}
  export NIGHT_RUNTIME NIGHT_AUTH AGENT
  night_validate_config
}

night_validate_config() {
  case "${NIGHT_RUNTIME:-}" in
    docker|computer) ;;
    *)
      echo "ERROR: NIGHT_RUNTIME must be docker or computer, not '${NIGHT_RUNTIME:-}'" >&2
      exit 1
      ;;
  esac
  case "${NIGHT_AUTH:-}" in
    plan|api_key) ;;
    *)
      echo "ERROR: NIGHT_AUTH must be plan or api_key, not '${NIGHT_AUTH:-}'" >&2
      exit 1
      ;;
  esac
  if [ "$NIGHT_RUNTIME" = "computer" ] && [ "${NIGHT_ACK_NO_SANDBOX:-}" != "1" ]; then
    echo "ERROR: computer mode needs NIGHT_ACK_NO_SANDBOX=1 in .agent-team/night.local.env" >&2
    echo "ERROR: there is no filesystem sandbox and no network allowlist; the agent runs as you." >&2
    exit 1
  fi
}

night_mount_home() {
  printf '%s\n' "${NIGHT_MOUNT_HOME:-$HOME}"
}

night_reject_mount_source() {
  local src=$1 home
  home=$(night_mount_home)
  case "$src" in
    "$home"|"$home/")
      echo "ERROR: refusing to mount the home directory" >&2
      return 1
      ;;
    "$home/.ssh"|"$home/.ssh/"*)
      echo "ERROR: refusing to mount an ssh path" >&2
      return 1
      ;;
    "$home/Library/Keychains"|"$home/Library/Keychains/"*)
      echo "ERROR: refusing to mount the keychain" >&2
      return 1
      ;;
    *Cookies*|*cookies*)
      echo "ERROR: refusing to mount browser data" >&2
      return 1
      ;;
  esac
  if [ -d "$src" ]; then
    echo "ERROR: refusing to mount a directory; plan auth mounts one credential file" >&2
    return 1
  fi
  if [ ! -f "$src" ]; then
    echo "ERROR: plan credential file is missing" >&2
    return 1
  fi
}

# Print docker -v arguments, one shell word per line. Read-only file mounts only.
night_plan_mount_lines() {
  [ "${NIGHT_AUTH:-api_key}" = "plan" ] || return 0
  local home agent dest src
  home=$(night_mount_home)
  agent=${AGENT:-claude}
  case "$agent" in
    claude)
      if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then
        return 0
      fi
      src=${NIGHT_CLAUDE_CREDENTIALS:-$home/.claude/.credentials.json}
      dest=/home/agent/.claude/.credentials.json
      ;;
    gemini)
      src=${NIGHT_GEMINI_OAUTH:-$home/.gemini/oauth_creds.json}
      dest=/home/agent/.gemini/oauth_creds.json
      ;;
    codex)
      src=${NIGHT_CODEX_AUTH:-$home/.codex/auth.json}
      dest=/home/agent/.codex/auth.json
      ;;
    *)
      return 0
      ;;
  esac
  night_reject_mount_source "$src"
  printf '%s\n' -v "${src}:${dest}:ro"
}

night_auth_ok() {
  local agent=${AGENT:-claude}
  case "$NIGHT_AUTH" in
    api_key)
      case "$agent" in
        claude) [ -n "${ANTHROPIC_API_KEY:-}" ] || { echo "ERROR: api_key auth for claude needs ANTHROPIC_API_KEY (use a key with a provider budget)" >&2; return 1; } ;;
        gemini) [ -n "${GEMINI_API_KEY:-${GOOGLE_API_KEY:-}}" ] || { echo "ERROR: api_key auth for gemini needs GEMINI_API_KEY" >&2; return 1; } ;;
        codex) [ -n "${OPENAI_API_KEY:-}" ] || { echo "ERROR: api_key auth for codex needs OPENAI_API_KEY" >&2; return 1; } ;;
        grok) [ -n "${XAI_API_KEY:-}" ] || { echo "ERROR: api_key auth for grok needs XAI_API_KEY" >&2; return 1; } ;;
        aider) [ -n "${OPENAI_API_KEY:-${ANTHROPIC_API_KEY:-${GEMINI_API_KEY:-}}}" ] || { echo "ERROR: api_key auth for aider needs the provider key for its model" >&2; return 1; } ;;
        cursor) echo "ERROR: cursor has no verified headless API-key login in this template. Set NIGHT_AUTH=plan only after a dry run confirms the credential file, or do not use cursor for the night team." >&2; return 1 ;;
        devin) echo "ERROR: devin has no local headless command in this template." >&2; return 1 ;;
        *) echo "ERROR: no api_key auth is defined for AGENT=$agent" >&2; return 1 ;;
      esac
      ;;
    plan)
      case "$agent" in
        claude)
          if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then
            return 0
          fi
          night_plan_mount_lines >/dev/null
          ;;
        gemini|codex)
          night_plan_mount_lines >/dev/null
          ;;
        grok)
          echo "ERROR: grok has no verified headless subscription login. Headless Grok uses XAI_API_KEY. Set NIGHT_AUTH=api_key." >&2
          return 1
          ;;
        aider)
          echo "ERROR: aider has no subscription login. Set NIGHT_AUTH=api_key and the provider key for its model." >&2
          return 1
          ;;
        cursor)
          echo "ERROR: cursor plan login is not a verified headless credential file. Refusing to mount a home directory or guess a path." >&2
          return 1
          ;;
        devin)
          echo "ERROR: devin has no local headless command, so plan login cannot be passed into the night team." >&2
          return 1
          ;;
        *)
          echo "ERROR: no plan login is defined for AGENT=$agent" >&2
          return 1
          ;;
      esac
      ;;
  esac
}

night_config_show() {
  night_load_config
  printf '%s\n' \
    "runtime=$NIGHT_RUNTIME" \
    "auth=$NIGHT_AUTH" \
    "agent=$AGENT" \
    "ack=${NIGHT_ACK_NO_SANDBOX:-}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-show}" in
    show) night_config_show ;;
    plan-mounts)
      night_load_config
      night_plan_mount_lines
      ;;
    auth-ok)
      night_load_config
      night_auth_ok
      ;;
    *)
      echo "usage: night/config.sh show|plan-mounts|auth-ok" >&2
      exit 2
      ;;
  esac
fi
