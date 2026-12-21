#!/bin/bash
# Build the LAN Devil standalone image. Usage: image/build.sh STEP
#   all       fetch, drivers, image, check -> build/landevil-cardputerzero-*.img.xz
#   test      the app's unit tests, in the build container
#   preview   render the app's screens into build/preview
#   smoke     boot the last image in QEMU (no LCD, keys or Ethernet there)
#   fetch | drivers | rootfs | image | check | shell   one step
# Needs rootless podman; on x86 also qemu-aarch64 binfmt. Never writes to a
# disk: flash the result with Raspberry Pi Imager.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
tag=localhost/landevil-image-build
step=${1:?usage: image/build.sh all|test|preview|fetch|drivers|rootfs|image|check|smoke|shell}
tz=${TZ_NAME:-$(readlink -f /etc/localtime | sed -n 's|.*/zoneinfo/||p')}

if [ "$step" = smoke ]; then
    podman build -q -t "$tag-smoke" "$repo/image/smoke" >/dev/null
    exec podman run --rm -v "$repo:/src:ro" -v landevil-image:/work:ro -v "$repo/build:/out" \
        "$tag-smoke" bash /src/image/smoke/smoke.sh
fi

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
    run fetch
    run drivers & a=$!
    run rootfs & b=$!
    wait $a; wait $b
    run image
    run check
    # Native, so much faster than in the emulated container.
    for img in "$repo"/build/landevil-cardputerzero-*.img; do
        echo "compressing ${img##*/}"
        nice xz -T0 -6 -f "$img"
        (cd "$repo/build" && sha256sum "${img##*/}.xz" > "${img##*/}.sha256")
        ls -lh "$img.xz"
    done
else
    run "$@"
fi
