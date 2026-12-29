#!/bin/env bash

ROOT="$(cd "$(dirname "$0")" && pwd)"
IMAGE=capwap-sta-build
RUNTIME_IMAGE=capwap-sta-runtime
NAME=capwap-sta
WORK="$ROOT/build/test"

up() {
    [ -x "$ROOT/build/capwap-sta" ] || { echo "missing build/capwap-sta; run ./dev.sh build" >&2; exit 1; }
    docker container rm -f "$NAME" >/dev/null 2>&1 || true
    docker run --rm --entrypoint sh -v "$ROOT/build:/out" "$RUNTIME_IMAGE" -c 'rm -rf /out/test' >/dev/null 2>&1 || true
    mkdir -p "$WORK/data" "$WORK/out1" "$WORK/out2"
    head -c 40000 /dev/urandom > "$WORK/data/a.bin"
    head -c 25000 /dev/urandom > "$WORK/data/b.bin"

    docker run -d --name "$NAME" --network none \
        --cap-add NET_ADMIN --device /dev/net/tun \
        -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        -v "$ROOT/build/capwap-sta:/app/capwap-sta:ro" \
        -v "$ROOT/loopback.sh:/app/loopback.sh:ro" \
        -v "$WORK:/work" \
        "$RUNTIME_IMAGE" sh /app/loopback.sh >/dev/null
    echo "started $NAME (sta1 <-> sta2 file exchange)"
}

case "$1" in
image)
    docker build --network=host -f "$ROOT/Dockerfile.build" -t "$IMAGE" "$ROOT"
    docker build --network=host -f "$ROOT/Dockerfile.runtime" -t "$RUNTIME_IMAGE" "$ROOT"
    ;;
build)
    mkdir -p "$ROOT/build"
    docker run --rm --network=host \
        -v "$ROOT/capwap-sta:/src:ro" \
        -v "$ROOT/build:/app/build" \
        "$IMAGE" \
        gcc -Wall -Wextra -Wpedantic -o /app/build/capwap-sta /src/sta.c
    ;;
up)
    up
    ;;
down)
    docker container rm -f "$NAME" >/dev/null 2>&1 && echo "stopped $NAME" || echo "$NAME not running"
    ;;
log)
    docker container logs "$NAME"
    ;;
clean)
    docker container rm -f "$NAME" >/dev/null 2>&1 || true
    if [ -d "$ROOT/build" ]; then
        docker run --rm -v "$ROOT/build:/out" --entrypoint sh "$RUNTIME_IMAGE" -c 'rm -rf /out/*' >/dev/null 2>&1 || true
        rm -rf "$ROOT/build"
    fi
    docker image rm -f "$IMAGE" "$RUNTIME_IMAGE" >/dev/null 2>&1 || true
    docker builder prune -f >/dev/null 2>&1 || true
    echo "Removed $NAME container, $IMAGE, $RUNTIME_IMAGE, build cache and $ROOT/build"
    ;;
*)
    echo "Usage: ./dev.sh [image|build|up|down|log|clean]"
    ;;
esac
