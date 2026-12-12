#!/usr/bin/env bash
# Blocks pushes to main or night, force-pushes, ref deletes, and hook bypasses.
#   git-guard.sh pre-push              # git pre-push hook (refs on stdin)
#   git-guard.sh check-git <git-args>  # exit 1 when a git command must not run
# Day and night agents both use this. Humans do too: nobody force-pushes main.
set -euo pipefail

die() { echo "git-guard: $*" >&2; exit 1; }

zero() {
  case $1 in
    0000000000000000000000000000000000000000) return 0 ;;
    *) return 1 ;;
  esac
}

protected_dest() {
  local ref=$1
  case $ref in
    refs/heads/main|refs/heads/night|main|night) return 0 ;;
    *:refs/heads/main|*:refs/heads/night|*:main|*:night) return 0 ;;
    refs/heads/main:*|refs/heads/night:*) return 0 ;;
    *) return 1 ;;
  esac
}

check_update() {
  local local_sha=$1 remote_ref=$2 remote_sha=$3
  if protected_dest "$remote_ref"; then
    die "refusing to push $remote_ref (main and night move only through a reviewed pull request)"
  fi
  if zero "$local_sha"; then
    die "refusing to delete $remote_ref"
  fi
  if ! zero "$remote_sha"; then
    if ! git merge-base --is-ancestor "$remote_sha" "$local_sha" 2>/dev/null; then
      die "refusing force-push of $remote_ref"
    fi
  fi
}

pre_push() {
  local local_ref local_sha remote_ref remote_sha
  while read -r local_ref local_sha remote_ref remote_sha; do
    [ -n "${remote_ref:-}" ] || continue
    check_update "$local_sha" "$remote_ref" "$remote_sha"
    # local_ref is the client's name for the same update; the remote ref is what we police.
    : "$local_ref"
  done
  return 0
}

check_git() {
  local arg dest prev="" sub="" expect=""
  for arg in "$@"; do
    case $arg in
      *hooksPath*) die "refusing to override core.hooksPath" ;;
      --no-verify|--no-verify=*) die "refusing --no-verify" ;;
    esac
    if [ "$prev" = "-c" ]; then
      case $arg in
        *hooksPath*) die "refusing to override core.hooksPath" ;;
      esac
    fi
    prev=$arg
  done
  for arg in "$@"; do
    if [ -n "$expect" ]; then
      expect=""
      continue
    fi
    case $arg in
      -C|-c|--git-dir|--work-tree|--namespace|--config-env)
        expect=1
        ;;
      -*) ;;
      *)
        sub=$arg
        break
        ;;
    esac
  done
  [ "$sub" = "push" ] || return 0
  for arg in "$@"; do
    case $arg in
      --force|--force=*|--force-with-lease|--force-with-lease=*|--force-if-includes|--force-if-includes=*)
        die "refusing force-push"
        ;;
      --mirror|--all|--delete|--delete=*)
        die "refusing git push $arg"
        ;;
      --no-verify|--no-verify=*)
        die "refusing --no-verify"
        ;;
      -*)
        case $arg in
          --*) ;;
          -*f*) die "refusing force-push flag $arg" ;;
        esac
        ;;
      *)
        arg=${arg#+}
        if protected_dest "$arg"; then
          die "refusing to push $arg"
        fi
        dest=${arg#*:}
        if [ "$dest" != "$arg" ] && protected_dest "$dest"; then
          die "refusing to push $arg"
        fi
        ;;
    esac
  done
}

case ${1:-} in
  pre-push)
    shift
    pre_push
    ;;
  check-git)
    shift
    check_git "$@"
    ;;
  *)
    echo "usage: git-guard.sh pre-push | check-git <args>" >&2
    exit 2
    ;;
esac
