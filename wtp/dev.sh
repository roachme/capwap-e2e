#!/bin/env bash

ROOT="$(cd "$(dirname "$0")" && pwd)"
IMAGE=capwap-wtp-build
RUNTIME_IMAGE=capwap-wtp-runtime
NAME=capwap-wtp

if [ "$1" = "image" ]; then
    docker build --network=host -f "$ROOT/docker/Dockerfile.build" -t "$IMAGE" "$ROOT/docker"
    docker build --network=host -f "$ROOT/docker/Dockerfile.runtime" -t "$RUNTIME_IMAGE" "$ROOT/docker"
elif [ "$1" = "build" ]; then
    mkdir -p "$ROOT/build"
    docker run --rm --network=host \
        -v "$ROOT/capwap-wtp:/src/capwap-wtp:ro" \
        -v "$ROOT/openwrt/feeds:/feeds-src:ro" \
        -v "$ROOT/build:/out" \
        "$IMAGE" sh -c '
            set -e
            cd /builder
            [ -f feeds.conf ] || cp feeds.conf.default feeds.conf
            grep -q "^src-link capwap " feeds.conf || echo "src-link capwap /feeds-src/capwap" >> feeds.conf
            ./scripts/feeds update packages >/dev/null 2>&1
            ./scripts/feeds update capwap >/dev/null 2>&1
            ./scripts/feeds install -p capwap -a
            echo "CONFIG_PACKAGE_capwap-wtp=m" >> .config
            make defconfig >/dev/null
            make package/capwap-wtp/compile V=s -j"$(nproc)"
            find bin -name "capwap-wtp*.apk" -exec cp -v {} /out/ \;
        '
elif [ "$1" = "shell" ]; then
    docker run --rm -it --network=host \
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
else
    echo "Usage: ./dev.sh [image|build|shell|up|down|log]"
fi
