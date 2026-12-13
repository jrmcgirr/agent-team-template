#!/usr/bin/env bash
# Download a pinned bd, bdh, or gh archive, check it against scripts/tool-checksums.txt,
# and install the binary. Refuses to extract if the checksum does not match.
#   scripts/verify-tool.sh <bd|bdh|gh> <version> <os> <arch> [dest-dir]
# os/arch examples: linux amd64, linux arm64, darwin arm64, darwin amd64.
set -euo pipefail

name=${1:?tool}
ver=${2:?version}
os=${3:?os}
arch=${4:?arch}
dest=${5:-"$HOME/.local/bin"}
sums=${TOOL_CHECKSUMS:-$(cd "$(dirname "$0")" && pwd)/tool-checksums.txt}

case $name in
  bd)
    repo=gastownhall/beads
    file="beads_${ver}_${os}_${arch}.tar.gz"
    bin=bd
    layout=flat
    ;;
  bdh)
    repo=awebai/bdh
    file="bdh_${ver}_${os}_${arch}.tar.gz"
    bin=bdh
    layout=flat
    ;;
  gh)
    repo=cli/cli
    case $os in
      darwin) gh_os=macOS ;;
      *) gh_os=$os ;;
    esac
    case $arch in
      amd64|arm64) ;;
      *) echo "ERROR: gh arch must be amd64 or arm64" >&2; exit 2 ;;
    esac
    if [ "$gh_os" = macOS ]; then
      file="gh_${ver}_${gh_os}_${arch}.zip"
      layout=zip
    else
      file="gh_${ver}_${gh_os}_${arch}.tar.gz"
      layout=ghdir
    fi
    bin=gh
    ;;
  *)
    echo "ERROR: unknown tool $name (expected bd, bdh, or gh)" >&2
    exit 2
    ;;
esac

hex=$(awk -v f="$file" '$1=="sha256" && $3==f {print $2}' "$sums")
[ -n "$hex" ] || { echo "ERROR: no sha256 for $file in $sums" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
url="https://github.com/${repo}/releases/download/v${ver}/${file}"
curl -fsSL "$url" -o "$work/$file"
echo "$hex  $work/$file" | sha256sum -c -

mkdir -p "$dest"
case $layout in
  flat)
    tar -xzf "$work/$file" -C "$dest" "$bin"
    ;;
  ghdir)
    tar -xzf "$work/$file" -C "$work"
    found=$(find "$work" -type f -name gh -path '*/bin/gh' | head -n 1)
    [ -n "$found" ] || { echo "ERROR: gh binary not in archive" >&2; exit 1; }
    mv -f "$found" "$dest/gh"
    ;;
  zip)
    unzip -q "$work/$file" -d "$work/zip"
    found=$(find "$work/zip" -type f -name gh | head -n 1)
    [ -n "$found" ] || { echo "ERROR: gh binary not in zip" >&2; exit 1; }
    mv -f "$found" "$dest/gh"
    ;;
esac
chmod 755 "$dest/$bin"
echo "installed $dest/$bin"
