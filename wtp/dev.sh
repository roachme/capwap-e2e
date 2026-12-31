#!/bin/env bash

ROOT="$(cd "$(dirname "$0")" && pwd)"
IMAGE=capwap-wtp-build
RUNTIME_IMAGE=capwap-wtp-runtime
NAME=capwap-wtp
DEV_CONTAINER=capwap-wtp-builder
CACHE=(
    -v capwap-wtp-feeds:/builder/feeds
    -v capwap-wtp-build-dir:/builder/build_dir
    -v capwap-wtp-staging:/builder/staging_dir
    -v capwap-wtp-dl:/builder/dl
)

hwsim_phys() {
    local p
    for p in $(ls /sys/class/ieee80211); do
        if [ ! -e "/sys/class/ieee80211/$p/device" ] || readlink -f "/sys/class/ieee80211/$p/device" | grep -q hwsim; then
            echo "$p"
        fi
    done
}

# Ensure the persistent build container is running with volumes + sources.
ensure_builder() {
    if ! docker ps --format '{{.Names}}' | grep -qx "$DEV_CONTAINER"; then
        docker run --rm -u root "${CACHE[@]}" "$IMAGE" \
            chown buildbot:buildbot /builder/feeds /builder/build_dir /builder/staging_dir /builder/dl
        docker run -d --name "$DEV_CONTAINER" --network=host "${CACHE[@]}" \
            -v "$ROOT/capwap-wtp:/src/capwap-wtp:ro" \
            -v "$ROOT/feed:/feeds-src:ro" \
            -v "$ROOT/build:/out" \
            -v "$ROOT/docker:/builder/host-docker:ro" \
            "$IMAGE" tail -f /dev/null >/dev/null
    fi
}

if [ "$1" = "image" ]; then
    docker build --network=host -f "$ROOT/docker/Dockerfile.build" -t "$IMAGE" "$ROOT/docker"
    docker build --network=host -f "$ROOT/docker/Dockerfile.runtime" -t "$RUNTIME_IMAGE" "$ROOT"
elif [ "$1" = "build" ]; then
    mkdir -p "$ROOT/build"
    # Keep a persistent build container alive instead of `docker run --rm` per
    # build. That preserves OpenWrt's .config, feed links and build_dir stamps
    # across builds, so each build is a small incremental step rather than a
    # full re-provision + rebuild.
    ensure_builder
    docker exec -u buildbot "$DEV_CONTAINER" sh -c '
        set -e
        cd /builder

        # Provision once (marker lives in the container write layer).
        if [ ! -f .capwap-wtp-provisioned ]; then
            [ -f feeds.conf ] || cp feeds.conf.default feeds.conf
            grep -q "^src-link capwap " feeds.conf || echo "src-link capwap /feeds-src" >> feeds.conf
            # The SDK tarball only ships kernel+toolchain under /builder/package;
            # the real package tree (slots uci, ubus, libubox) lives in the OpenWrt
            # git repo and is pulled in by feeds update base. Without it, libuci /
            # libubus never exist, so <uci.h> is missing and wtp cannot compile.
            ./scripts/feeds update base
            ./scripts/feeds update capwap
            ./scripts/feeds install -p base uci ubus libubox
            ./scripts/feeds install -p capwap -a
            echo "CONFIG_PACKAGE_libuci=m" >> .config
            echo "CONFIG_PACKAGE_libubus=m" >> .config
            echo "CONFIG_PACKAGE_libubox=m" >> .config
            echo "CONFIG_PACKAGE_capwap-wtp=m" >> .config
        fi

        # MAIN FIX: CONFIG_AUTOREMOVE (default y) wipes every build dir after
        # each compile, forcing a full rebuild of wtp + all deps on every run.
        # Disable it so deps are built once and wtp rebuilds incrementally.
        grep -q "^# CONFIG_AUTOREMOVE is not set" .config || echo "# CONFIG_AUTOREMOVE is not set" >> .config
        make defconfig >/dev/null
        grep -q "^# CONFIG_AUTOREMOVE is not set" .config || echo "# CONFIG_AUTOREMOVE is not set" >> .config

        # Only wtp is rebuilt; its deps are already built and persisted.
        # Force the source mirror up front (Build/Prepare can be skipped when
        # OpenWrt thinks the package is already built), so host edits are always
        # reflected and stale build_dir files are removed.
        PKG=/builder/build_dir/target-x86_64_musl/capwap-wtp-0.1.1
        mkdir -p "$PKG"
        rsync -a --delete --exclude=build --exclude='*.o' --exclude=.git \
            --exclude='ipkg-*' --exclude='apk-*' \
            /src/capwap-wtp/ "$PKG"/
        rm -f "$PKG/common/pcap.c"

        make package/feeds/capwap/wtp/compile V=s -j"$(nproc)"
        find bin -name "capwap-wtp*.apk" -exec cp -v {} /out/ \;
        touch .capwap-wtp-provisioned
    '
elif [ "$1" = "fast" ]; then
    # Fast incremental build that bypasses OpenWrt's top-level make (which
    # re-evaluates the whole package graph every time, several seconds even
    # for a no-op). Compiles only changed wtp objects and repackages the .apk
    # directly from the staged files -> sub-second rebuilds.
    ensure_builder
    # fast-build.sh repurposes the apk staging tree produced by a full build.
    if ! docker exec "$DEV_CONTAINER" sh -c '[ -d /builder/build_dir/target-x86_64_musl/capwap-wtp-0.1.1/apk-x86_64/capwap-wtp ]'; then
        echo "Running a full build first to populate apk staging..." >&2
        docker exec -u buildbot "$DEV_CONTAINER" sh -c '
            set -e
            cd /builder
            [ -f .capwap-wtp-provisioned ] || { echo "unprovisioned; run ./dev.sh build once" >&2; exit 1; }
            make package/feeds/capwap/wtp/compile V=s -j"$(nproc)"
            find bin -name "capwap-wtp*.apk" -exec cp {} /out/ \;
        '
    fi
    docker exec -u buildbot "$DEV_CONTAINER" bash /builder/host-docker/fast-build.sh
elif [ "$1" = "shell" ]; then
    docker run --rm -it --network=host -u buildbot "${CACHE[@]}" \
        -v "$ROOT/capwap-wtp:/src/capwap-wtp:ro" \
        -v "$ROOT/feed:/feeds-src:ro" \
        -v "$ROOT/build:/out" \
        -w /builder \
        "$IMAGE" bash
elif [ "$1" = "up" ]; then
    apk_file=$(ls "$ROOT"/build/capwap-wtp-*.apk 2>/dev/null | tail -1)
    if [ -z "$apk_file" ]; then
        echo "No capwap-wtp .apk in build/; run ./dev.sh build first" >&2
        exit 1
    fi
    n="${2:-1}"
    if ! lsmod | grep -q '^mac80211_hwsim '; then
        sudo modprobe mac80211_hwsim radios=4 || { echo "failed to load mac80211_hwsim" >&2; exit 1; }
    fi
    phys=()
    mapfile -t phys < <(hwsim_phys)
    if [ ${#phys[@]} -lt 2 ]; then
        echo "need 2 free hwsim radios for WTP $n, found ${#phys[@]}" >&2
        exit 1
    fi

    docker network inspect capwap-e2e >/dev/null 2>&1 || docker network create --subnet 172.30.0.0/24 capwap-e2e >/dev/null
    docker run --name "$NAME$n" --rm -d --network capwap-e2e --ip "172.30.0.$((20 + n))" \
        --cap-add NET_ADMIN --device /dev/net/tun \
        -v "$ROOT/build:/pkg:ro" \
        "$RUNTIME_IMAGE" \
        sh -c "apk add --allow-untrusted /pkg/$(basename "$apk_file") >/dev/null || exit 1; uci set capwap-wtp.main.name=WTP-AP-0$n && uci set capwap-wtp.main.id=$n && uci set capwap-wtp.main.interface=wtp0 && uci set capwap-wtp.main.ac_address=172.30.0.10 && uci commit capwap-wtp || exit 1; mkdir -p /var/run/ubus; ubusd & sleep 1; rpcd & netifd & exec capwap-wtp"
    echo "started $NAME$n at 172.30.0.$((20 + n))"

    pid=$(docker inspect -f '{{.State.Pid}}' "$NAME$n")
    for i in 0 1; do
        if ! docker run --rm --net=host --pid=host --privileged "$RUNTIME_IMAGE" iw phy "${phys[$i]}" set netns "$pid"; then
            echo "failed to move ${phys[$i]} into $NAME$n" >&2
            exit 1
        fi
        echo "moved ${phys[$i]} into $NAME$n"
    done
    docker exec "$NAME$n" wifi-up
    echo "radios up in $NAME$n"
elif [ "$1" = "down" ]; then
    docker ps -aq --filter name="^$NAME" | xargs -r docker rm -f >/dev/null
    docker rm -f "$DEV_CONTAINER" >/dev/null 2>&1 || true
elif [ "$1" = "log" ]; then
    for c in $(docker ps -a --format '{{.Names}}' --filter name="^$NAME"); do
        echo "=== $c"
        docker container logs "$c" 2>&1 | tail -40
    done
elif [ "$1" = "clean" ]; then
    docker ps -aq --filter name="^$NAME" | xargs -r docker rm -f >/dev/null 2>&1 || true
    docker rm -f "$DEV_CONTAINER" >/dev/null 2>&1 || true
    if [ -d "$ROOT/build" ]; then
        docker run --rm -v "$ROOT/build:/out" --entrypoint sh "$RUNTIME_IMAGE" -c 'rm -rf /out/*' >/dev/null 2>&1 || true
        rm -rf "$ROOT/build"
    fi
    docker image rm -f "$IMAGE" "$RUNTIME_IMAGE" >/dev/null 2>&1 || true
    docker volume rm capwap-sdk-25 capwap-wtp-feeds capwap-wtp-build-dir capwap-wtp-staging capwap-wtp-dl >/dev/null 2>&1 || true
    docker builder prune -f >/dev/null 2>&1 || true
    echo "Removed $IMAGE, $RUNTIME_IMAGE, capwap-sdk-25 volume, build cache and $ROOT/build"
elif [ "$1" = "clean-build" ]; then
    docker ps -aq --filter name="^$NAME" | xargs -r docker rm -f >/dev/null 2>&1 || true
    if [ -d "$ROOT/build" ]; then
        docker run --rm -v "$ROOT/build:/out" --entrypoint sh "$RUNTIME_IMAGE" -c 'rm -rf /out/*' >/dev/null 2>&1 || true
        rm -rf "$ROOT/build"
    fi
    echo "Removed $ROOT/build"
elif [ "$1" = "cache" ]; then
    # Remove only the persistent OpenWrt build-state volumes (build_dir, feeds,
    # staging, dl) that /builder holds across builds. These are where stale
    # objects like a corrupt/cached src/wtp.c can hide; clearing them forces a
    # full re-provision and compile on the next ./dev.sh build. Unlike `clean`,
    # the images and $ROOT/build.apk output are left intact.
    docker ps -aq --filter name="^$NAME" | xargs -r docker rm -f >/dev/null 2>&1 || true
    docker rm -f "$DEV_CONTAINER" >/dev/null 2>&1 || true
    docker volume rm capwap-wtp-feeds capwap-wtp-build-dir capwap-wtp-staging capwap-wtp-dl >/dev/null 2>&1 || true
    echo "Removed capwap-wtp produce caches (build_dir, feeds, staging, dl volumes)"
else
    echo "Usage: ./dev.sh [image|build|fast|shell|up|down|log|clean|clean-build|cache]"
fi
