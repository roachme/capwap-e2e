#!/bin/env bash

ROOT="$(cd "$(dirname "$0")" && pwd)"
IMAGE=capwap-sta-build
RUNTIME_IMAGE=capwap-sta-runtime
NAME=capwap-sta
WORK="$ROOT/build/test"

RNET=capwap-sta-route
RSUBNET=172.31.0.0/24
RAC_IP=172.31.0.10
RWTP1_IP=172.31.0.21
RWTP2_IP=172.31.0.22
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
    local root_wtp="$ROOT/../wtp/build" root_ac="$ROOT/../ac/build/ac"
    [ -x "$root_ac" ] || { echo "missing ac/build/ac; run ac/dev.sh build" >&2; exit 1; }
    ls "$root_wtp"/capwap-wtp-*.apk >/dev/null 2>&1 || { echo "missing wtp apk; run wtp/dev.sh build" >&2; exit 1; }
    [ -x "$ROOT/build/capwap-sta" ] || { echo "missing build/capwap-sta; run ./dev.sh build" >&2; exit 1; }
    docker image inspect capwap-ac-runtime >/dev/null 2>&1 || { echo "missing capwap-ac-runtime; run ac/dev.sh image" >&2; exit 1; }
    docker image inspect capwap-wtp-runtime >/dev/null 2>&1 || { echo "missing capwap-wtp-runtime; run wtp/dev.sh image" >&2; exit 1; }

    route_down >/dev/null 2>&1
    docker run --rm --entrypoint sh -v "$ROOT/build:/out" "$RUNTIME_IMAGE" -c 'rm -rf /out/route' >/dev/null 2>&1 || true
    local w="$ROOT/build/route"
    mkdir -p "$w/data" "$w/out1" "$w/out2"
    head -c 40000 /dev/urandom > "$w/data/site1.bin"
    head -c 25000 /dev/urandom > "$w/data/site2.bin"

    docker network create --subnet "$RSUBNET" "$RNET" >/dev/null

    docker run -d --name capwap-sta-ac --network "$RNET" --ip "$RAC_IP" \
        -v "$root_ac:/app/ac:ro" \
        capwap-ac-runtime /app/ac >/dev/null

    local n
    for n in 1 2; do
        local ip_var="RWTP${n}_IP"
        docker run -d --name "capwap-sta-wtp$n" --network "$RNET" --ip "${!ip_var}" \
            --cap-add NET_ADMIN --device /dev/net/tun \
            -e CW_AC_IP="$RAC_IP" -e CW_WTP_NAME="WTP-AP-0$n" -e CW_WTP_ID="$n" -e CW_WTP_TAP=wtp0 \
            -v "$root_wtp:/pkg:ro" \
            capwap-wtp-runtime \
            sh -c 'apk add --allow-untrusted /pkg/capwap-wtp-*.apk >/dev/null && exec wtp' >/dev/null
    done

    local sta1_mac=$RSTA1_MAC sta2_mac=$RSTA2_MAC
    docker run -d --name capwap-sta-sta1 --network "container:capwap-sta-wtp1" \
        --cap-add NET_ADMIN --device /dev/net/tun \
        -e STA_MAC="$sta1_mac" -e PEER_MAC="$sta2_mac" -e SEND=site1.bin -e TAG=sta1 -e OUT=/work/out1 \
        -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        -v "$ROOT/build/capwap-sta:/app/capwap-sta:ro" \
        -v "$ROOT/site.sh:/app/site.sh:ro" \
        -v "$w:/work" \
        "$RUNTIME_IMAGE" sh /app/site.sh >/dev/null
    docker run -d --name capwap-sta-sta2 --network "container:capwap-sta-wtp2" \
        --cap-add NET_ADMIN --device /dev/net/tun \
        -e STA_MAC="$sta2_mac" -e PEER_MAC="$sta1_mac" -e SEND=site2.bin -e TAG=sta2 -e OUT=/work/out2 \
        -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        -v "$ROOT/build/capwap-sta:/app/capwap-sta:ro" \
        -v "$ROOT/site.sh:/app/site.sh:ro" \
        -v "$w:/work" \
        "$RUNTIME_IMAGE" sh /app/site.sh >/dev/null
    echo "started route: sta1 -> wtp1 -> ac -> wtp2 -> sta2 (and back)"
}

route_down() {
    docker rm -f capwap-sta-sta1 capwap-sta-sta2 capwap-sta-wtp1 capwap-sta-wtp2 capwap-sta-ac >/dev/null 2>&1 || true
    docker network rm "$RNET" >/dev/null 2>&1 || true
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
route)
    route_up
    ;;
down)
    docker container rm -f "$NAME" >/dev/null 2>&1 && echo "stopped $NAME" || true
    route_down
    echo "down"
    ;;
log)
    for c in "$NAME" capwap-sta-ac capwap-sta-wtp1 capwap-sta-sta1 capwap-sta-wtp2 capwap-sta-sta2; do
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
