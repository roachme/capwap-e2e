#!/bin/env bash
# Loopback test: starts the sta container (see ./dev.sh up), waits for it to
# finish, then checks that each station received the other's file intact.

ROOT="$(cd "$(dirname "$0")" && pwd)"
WORK="$ROOT/build/test"

"$ROOT/dev.sh" up || exit 1
rc=$(docker wait capwap-sta)
if [ "$rc" -ne 0 ]; then
    docker logs capwap-sta
    echo "FAIL: station container exited with status $rc" >&2
    exit 1
fi
if cmp -s "$WORK/out2/a.bin" "$WORK/data/a.bin" && cmp -s "$WORK/out1/b.bin" "$WORK/data/b.bin"; then
    echo "PASS: sta1 -> sta2 and sta2 -> sta1 files match"
else
    docker logs capwap-sta
    echo "FAIL: received files differ or are missing" >&2
    exit 1
fi
