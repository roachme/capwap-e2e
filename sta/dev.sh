#!/bin/env bash

ROOT="$(cd "$(dirname "$0")" && pwd)"
IMAGE=capwap-sta-build
RUNTIME_IMAGE=capwap-sta-runtime
NAME=capwap-sta
WORK="$ROOT/build/test"

RSTA1_MAC=02:00:00:00:00:01
RSTA2_MAC=02:00:00:00:00:02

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

route_up() {
    [ -x "$ROOT/build/capwap-sta" ] || { echo "missing build/capwap-sta; run ./dev.sh build" >&2; exit 1; }
    local n
    for n in capwap-wtp1 capwap-wtp2; do
        if [ "$(docker inspect -f '{{.State.Running}}' "$n" 2>/dev/null)" != "true" ]; then
            echo "$n is not running; run 'make up' from the repo root (or ac/dev.sh up and wtp/dev.sh up 1 and 2)" >&2
            exit 1
        fi
    done

    route_down >/dev/null 2>&1
    docker run --rm --entrypoint sh -v "$ROOT/build:/out" "$RUNTIME_IMAGE" -c 'rm -rf /out/route' >/dev/null 2>&1 || true
    local w="$ROOT/build/route"
    mkdir -p "$w/data" "$w/out1" "$w/out2"
    head -c 40000 /dev/urandom > "$w/data/site1.bin"
    head -c 25000 /dev/urandom > "$w/data/site2.bin"

    docker run -d --name capwap-sta1 --network "container:capwap-wtp1" \
        --cap-add NET_ADMIN --device /dev/net/tun \
        -e STA_MAC="$RSTA1_MAC" -e PEER_MAC="$RSTA2_MAC" -e SEND=site1.bin -e TAG=sta1 -e OUT=/work/out1 \
        -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        -v "$ROOT/build/capwap-sta:/app/capwap-sta:ro" \
        -v "$ROOT/site.sh:/app/site.sh:ro" \
        -v "$w:/work" \
        "$RUNTIME_IMAGE" sh /app/site.sh >/dev/null
    docker run -d --name capwap-sta2 --network "container:capwap-wtp2" \
        --cap-add NET_ADMIN --device /dev/net/tun \
        -e STA_MAC="$RSTA2_MAC" -e PEER_MAC="$RSTA1_MAC" -e SEND=site2.bin -e TAG=sta2 -e OUT=/work/out2 \
        -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        -v "$ROOT/build/capwap-sta:/app/capwap-sta:ro" \
        -v "$ROOT/site.sh:/app/site.sh:ro" \
        -v "$w:/work" \
        "$RUNTIME_IMAGE" sh /app/site.sh >/dev/null
    echo "started route: sta1 -> wtp1 -> ac -> wtp2 -> sta2 (and back)"
}

route_down() {
    docker rm -f capwap-sta1 capwap-sta2 >/dev/null 2>&1 || true
}

case "$1" in
image)
    docker build --network=host -f "$ROOT/docker/Dockerfile.build" -t "$IMAGE" "$ROOT/docker"
    docker build --network=host -f "$ROOT/docker/Dockerfile.runtime" -t "$RUNTIME_IMAGE" "$ROOT/docker"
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
route)
    route_up
    ;;
down)
    docker container rm -f "$NAME" >/dev/null 2>&1 && echo "stopped $NAME" || true
    route_down
    echo "down"
    ;;
log)
    for c in "$NAME" capwap-sta1 capwap-sta2; do
        if docker container inspect "$c" >/dev/null 2>&1; then
            echo "=== $c"
            docker container logs "$c" 2>&1 | tail -40
        fi
    done
    ;;
clean)
    docker container rm -f "$NAME" >/dev/null 2>&1 || true
    route_down
    if [ -d "$ROOT/build" ]; then
        docker run --rm -v "$ROOT/build:/out" --entrypoint sh "$RUNTIME_IMAGE" -c 'rm -rf /out/*' >/dev/null 2>&1 || true
        rm -rf "$ROOT/build"
    fi
    docker image rm -f "$IMAGE" "$RUNTIME_IMAGE" >/dev/null 2>&1 || true
    docker builder prune -f >/dev/null 2>&1 || true
    echo "Removed $NAME, route containers, $IMAGE, $RUNTIME_IMAGE, build cache and $ROOT/build"
    ;;
*)
    echo "Usage: ./dev.sh [image|build|up|route|down|log|clean]"
    ;;
esac
