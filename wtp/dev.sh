#!/bin/env bash

ROOT="$(cd "$(dirname "$0")" && pwd)"
IMAGE=capwap-wtp-build
RUNTIME_IMAGE=capwap-wtp-runtime
NAME=capwap-wtp
CACHE=(
    -v capwap-wtp-feeds:/builder/feeds
    -v capwap-wtp-build-dir:/builder/build_dir
    -v capwap-wtp-staging:/builder/staging_dir
    -v capwap-wtp-dl:/builder/dl
)

if [ "$1" = "image" ]; then
    docker build --network=host -f "$ROOT/docker/Dockerfile.build" -t "$IMAGE" "$ROOT/docker"
    docker build --network=host -f "$ROOT/docker/Dockerfile.runtime" -t "$RUNTIME_IMAGE" "$ROOT/docker"
elif [ "$1" = "build" ]; then
    mkdir -p "$ROOT/build"
    docker run --rm -u root "${CACHE[@]}" "$IMAGE" \
        chown buildbot:buildbot /builder/feeds /builder/build_dir /builder/staging_dir /builder/dl
    docker run --rm --network=host "${CACHE[@]}" \
        -v "$ROOT/capwap-wtp:/src/capwap-wtp:ro" \
        -v "$ROOT/openwrt/feeds:/feeds-src:ro" \
        -v "$ROOT/build:/out" \
        "$IMAGE" sh -c '
            set -e
            cd /builder
            [ -f feeds.conf ] || cp feeds.conf.default feeds.conf
            grep -q "^src-link capwap " feeds.conf || echo "src-link capwap /feeds-src/capwap" >> feeds.conf
            [ -d feeds/packages/.git ] || ./scripts/feeds update packages >/dev/null 2>&1
            ./scripts/feeds update capwap >/dev/null 2>&1
            ./scripts/feeds install -p capwap -a
            echo "CONFIG_PACKAGE_capwap-wtp=m" >> .config
            make defconfig >/dev/null
            make package/capwap-wtp/compile V=s -j"$(nproc)"
            find bin -name "capwap-wtp*.apk" -exec cp -v {} /out/ \;
        '
elif [ "$1" = "shell" ]; then
    docker run --rm -it --network=host "${CACHE[@]}" \
        -v "$ROOT/capwap-wtp:/src/capwap-wtp:ro" \
        -v "$ROOT/openwrt/feeds:/feeds-src:ro" \
        -v "$ROOT/build:/out" \
        -w /builder \
        "$IMAGE" bash
elif [ "$1" = "up" ]; then
    apk_file=$(ls "$ROOT"/build/capwap-wtp-*.apk 2>/dev/null | tail -1)
    if [ -z "$apk_file" ]; then
        echo "No capwap-wtp .apk in build/; run ./dev.sh build first" >&2
        exit 1
    fi
    docker run --name "$NAME" --rm -d --network=host \
        -e CW_AC_IP -e CW_AC_PORT -e CW_WTP_NAME -e CW_WTP_ID -e CW_SRC_CTRL -e CW_SRC_DATA \
        -v "$ROOT/build:/pkg:ro" \
        "$RUNTIME_IMAGE" \
        sh -c "apk add --allow-untrusted /pkg/$(basename "$apk_file") && exec wtp"
elif [ "$1" = "down" ]; then
    docker container stop "$NAME"
elif [ "$1" = "log" ]; then
    docker container logs "$NAME"
elif [ "$1" = "clean" ]; then
    docker container rm -f "$NAME" >/dev/null 2>&1 || true
    if [ -d "$ROOT/build" ]; then
        docker run --rm -v "$ROOT/build:/out" --entrypoint sh "$RUNTIME_IMAGE" -c 'rm -rf /out/*' >/dev/null 2>&1 || true
        rm -rf "$ROOT/build"
    fi
    docker image rm -f "$IMAGE" "$RUNTIME_IMAGE" >/dev/null 2>&1 || true
    docker volume rm capwap-sdk-25 capwap-wtp-feeds capwap-wtp-build-dir capwap-wtp-staging capwap-wtp-dl >/dev/null 2>&1 || true
    docker builder prune -f >/dev/null 2>&1 || true
    echo "Removed $IMAGE, $RUNTIME_IMAGE, capwap-sdk-25 volume, build cache and $ROOT/build"
else
    echo "Usage: ./dev.sh [image|build|shell|up|down|log|clean]"
fi
