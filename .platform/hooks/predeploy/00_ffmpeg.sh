#!/bin/bash
# Runs before 00_install_sidekiq_service.sh stops the current worker.
set -euo pipefail
umask 022

# Use a retained month-end GPL build (libx264), never the floating latest URL.
tag=autobuild-2026-11-30-12-45
version=n9.1-7-gb19b76de55
case "$(uname -m)" in
  x86_64)
    target=linux64
    archive_sha=1baa4ab43583a6c9882e7c7e61ed3bf16f8f09254c9a4265d616c30fe1fdf173
    ffmpeg_sha=91e5b1045b9cd1f7d5449307f5b10d4a1a149ddd750af1ce1402127463c1c3e2
    ffprobe_sha=0a494e9faf6ece4df666acf9668c162748b2e7383f9bad3aabcdea539d51046d
    ;;
  aarch64)
    target=linuxarm64
    archive_sha=4d1269102e02fc809d6564c8c914b955e8210c7cda4a0ae6abaa8601a6388c0f
    ffmpeg_sha=05ac1835f102a72a7d58554d0056cb588ee6dd0480c436073d1e24cc311606fd
    ffprobe_sha=c1b028f02a1c09b4c2891910c8ad441486fc4236f02b6cfb90a806d19954fb9f
    ;;
  *) echo "Unsupported FFmpeg architecture: $(uname -m)" >&2; exit 1 ;;
esac

root=/opt/thinly-video
install -d -m 0755 -o root -g root "$root"

valid_pair() {
  local bin=$1
  [[ -x "$bin/ffmpeg" && -x "$bin/ffprobe" ]] || return 1
  printf '%s  %s\n' "$ffmpeg_sha" "$bin/ffmpeg" "$ffprobe_sha" "$bin/ffprobe" |
    sha256sum --check --status
}

# Exercise the worker's codecs and ImageMagick without booting Rails or using S3.
check_tools() {
  runuser -u webapp -- env -i PATH="$1:/usr/bin:/bin" timeout 60 /bin/bash -euo pipefail -s "$1" <<'CHECK'
trap 'echo "Video tool check failed for webapp at line $LINENO" >&2' ERR
[[ $(command -v ffmpeg) == "$1/ffmpeg" && $(command -v ffprobe) == "$1/ffprobe" ]]
dir=$(mktemp -d /tmp/thinly-video.XXXXXXXX)
trap 'rm -rf -- "$dir"' EXIT
cd "$dir"
ffmpeg -hide_banner -decoders | grep -E '^[ ]*V[^ ]* +hevc ' >/dev/null
ffmpeg -nostdin -v error -f lavfi -i testsrc2=size=320x180:rate=12 \
  -f lavfi -i anullsrc=r=48000:cl=stereo -t 1 -threads 2 \
  -c:v libx264 -pix_fmt yuv420p -c:a aac -movflags +faststart probe.mp4
ffprobe -v error -protocol_whitelist file -f mov -enable_drefs 0 \
  -show_entries stream=codec_name -of csv=p=0 probe.mp4 > codecs
grep -Fxq h264 codecs
grep -Fxq aac codecs
ffmpeg -nostdin -v error -threads 2 -i probe.mp4 -frames:v 1 -threads 1 frame.png
convert frame.png poster.webp
[[ $(identify -format '%m' poster.webp) == WEBP ]]
CHECK
  echo "FFmpeg $version ($target) ready for webapp: H.264, HEVC decoder, AAC, PNG and WebP"
}

if valid_pair "$root/current"; then
  check_tools "$root/current"
  exit 0
fi

asset="ffmpeg-$version-$target-gpl-9.1"
echo "Installing $asset"
stage=$(mktemp -d "$root/release.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  --connect-timeout 10 --max-time 90 --retry 2 --retry-max-time 150 \
  --output "$stage/tools.tar.xz" \
  "https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/download/$tag/$asset.tar.xz"
printf '%s  %s\n' "$archive_sha" "$stage/tools.tar.xz" | sha256sum --check
tar -xJf "$stage/tools.tar.xz" -C "$stage" --no-same-owner --strip-components=2 \
  "$asset/bin/ffmpeg" "$asset/bin/ffprobe"
rm -- "$stage/tools.tar.xz"
chmod 0755 "$stage" "$stage/ffmpeg" "$stage/ffprobe"
valid_pair "$stage" || { echo "FFmpeg binary checksum mismatch" >&2; exit 1; }
check_tools "$stage"

# Atomically replace the pair. Only retire directories created by this hook.
old=$(readlink "$root/current" || true)
ln -s "$stage" "$stage/current"
mv -Tf "$stage/current" "$root/current"
trap - EXIT
if [[ $old =~ ^/opt/thinly-video/release\.[[:alnum:]]{8}$ && $old != "$stage" ]]; then
  rm -rf -- "$old"
fi
