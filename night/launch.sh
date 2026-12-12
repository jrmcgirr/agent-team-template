#!/usr/bin/env bash
# Start N overnight agents, one container each.
#   night/launch.sh 3            # starts night-1..night-3
#   night/launch.sh stop         # kill switch: stops every night container
#   night/launch.sh logs night-2 # follow one agent's loop log
#   night/launch.sh preflight    # check tokens, firewall and bootstrap without starting work
#
# Needs night/night.env (copy night/night.env.example; never commit it).
# The image is built from this checkout. Launch from the main commit you intend to trust:
# the prompt, allowlist, hooks, and test runner are copied into the image from it.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

security=(
  --security-opt no-new-privileges
  --cap-drop ALL
  --cap-add NET_ADMIN
  --cap-add NET_RAW
  --pids-limit 512
)
pem=()
if [ -f night/github-app.pem ]; then
  pem=(-v "$root/night/github-app.pem:/run/night/github-app.pem:ro" -e GH_APP_PRIVATE_KEY_FILE=/run/night/github-app.pem)
fi

case "${1:-}" in
  stop)
    docker ps -q --filter label=__PROJECT__-night | xargs -r docker stop
    exit 0 ;;
  logs)
    docker logs -f "${2:?usage: launch.sh logs night-N}"
    exit 0 ;;
  preflight)
    [ -f night/night.env ] || { echo "ERROR: night/night.env missing (copy night.env.example)" >&2; exit 1; }
    echo "baking image from $(git rev-parse --short HEAD)"
    docker build -q -f night/Dockerfile -t __PROJECT__-night . >/dev/null
    # ${pem[@]+...} is safe on bash 3.2 with set -u when the array is empty.
    exec docker run --rm "${security[@]}" ${pem[@]+"${pem[@]}"} --env-file night/night.env \
      __PROJECT__-night bash /opt/night/preflight.sh ;;
  ''|*[!0-9]*)
    echo "usage: $0 <count> | stop | logs <name> | preflight" >&2
    exit 2 ;;
esac

[ -f night/night.env ] || { echo "ERROR: night/night.env missing (copy night.env.example)" >&2; exit 1; }

dirty=$(git status --porcelain | wc -l | tr -d ' ')
echo "baking image from $(git rev-parse --short HEAD) ($dirty uncommitted paths)"
docker build -f night/Dockerfile -t __PROJECT__-night .
run_id=$(date +%m%d-%H%M)
for i in $(seq 1 "$1"); do
  name="night-$i"
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d --name "$name" --label __PROJECT__-night \
    "${security[@]}" ${pem[@]+"${pem[@]}"} \
    --env-file night/night.env -e BEADHUB_ALIAS="$name-$run_id" \
    --memory 4g --cpus 2 \
    __PROJECT__-night
  echo "started $name (BeadHub alias $name-$run_id)"
  sleep 20
done
echo "Watch: bdh :status   |   Kill switch: night/launch.sh stop"
