#!/bin/bash
# Build the LAN Devil standalone image. Usage: image/build.sh STEP
#   all       fetch, drivers, image, check -> build/landevil-cardputerzero-*.img.xz
#   test      the app's unit tests, in the build container
#   preview   render the app's screens into build/preview
#   fetch | drivers | image | check | smoke | shell   one step
# Needs rootless podman; on x86 also qemu-aarch64 binfmt. Never writes to a
# disk: flash the result with Raspberry Pi Imager.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
tag=localhost/landevil-image-build
step=${1:?usage: image/build.sh all|test|preview|fetch|drivers|image|check|smoke|shell}
tz=${TZ_NAME:-$(readlink -f /etc/localtime | sed -n 's|.*/zoneinfo/||p')}

podman build -q --platform linux/arm64 -t "$tag" -f "$repo/image/Containerfile" "$repo/image" >/dev/null
mkdir -p "$repo/build"

run() {
    local tty=()
    [ "$1" = shell ] && tty=(-it)
    podman run --rm "${tty[@]}" --platform linux/arm64 --privileged \
        -v "$repo:/src:ro" -v landevil-image:/work -v "$repo/build:/out" \
        -e TZ_NAME="${tz:-Etc/UTC}" \
        "$tag" bash /src/image/build-image.sh "$@"
}

if [ "$step" = all ]; then
    for s in fetch drivers image check; do run "$s"; done
else
    run "$@"
fi
