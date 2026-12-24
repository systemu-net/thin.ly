#!/bin/bash
# Run from the repository root. Only the hook is mounted, read-only.
set -euo pipefail
docker run --rm -i \
  --mount "type=bind,src=$PWD/.platform/hooks/predeploy/00_ffmpeg.sh,dst=/hook,readonly" \
  amazonlinux:2023 /bin/bash -seu <<'TEST'
dnf -q install -y ImageMagick tar xz util-linux shadow-utils >/dev/null
useradd webapp
root=/opt/thinly-video
current=$root/current

# Cache the genuine download inside the disposable container for repair tests.
curl() {
  local output
  for arg in "$@"; do
    if [[ $arg == */tools.tar.xz ]]; then output=$arg; fi
  done
  case "$download" in
    fetch) /usr/bin/curl "$@" && cp "$output" /archive ;;
    offline) return 22 ;;
    corrupt) printf 'invalid archive' > "$output" ;;
    cached) cp /archive "$output" ;;
  esac
}
export -f curl

download=fetch bash /hook
first=$(readlink "$current")
runuser -u webapp -- test ! -w "$current/ffmpeg"
download=offline bash /hook
[[ $(readlink "$current") == "$first" ]]

# Force repair without changing permissions or the executable's size.
printf X | dd of="$current/ffprobe" bs=1 count=1 conv=notrunc status=none
for mode in offline corrupt; do
  if download=$mode bash /hook; then echo "Accepted $mode download"; exit 1; fi
  [[ $(readlink "$current") == "$first" ]]
done
chmod -x /usr/bin/convert
if download=cached bash /hook; then echo "Accepted missing ImageMagick"; exit 1; fi
[[ $(readlink "$current") == "$first" ]]
chmod +x /usr/bin/convert

download=cached bash /hook
[[ $(readlink "$current") != "$first" && ! -e $first ]]
releases=("$root"/release.*)
[[ ${#releases[@]} == 1 && ${releases[0]} == "$(readlink "$current")" ]]
echo "PASS: fresh install, offline reuse, failed updates and repair"
TEST
