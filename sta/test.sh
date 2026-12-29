#!/bin/env bash
# Usage: ./test.sh          loopback: two STAs on one bridge
#        ./test.sh route    routed: sta1 -> wtp1 -> ac -> wtp2 -> sta2
# Waits for the station containers to finish, then checks that each station
# received the other's file intact.

ROOT="$(cd "$(dirname "$0")" && pwd)"

if [ "$1" = "route" ]; then
    "$ROOT/dev.sh" route || exit 1
    W="$ROOT/build/route"
    SRC1="$W/data/site1.bin"; SRC2="$W/data/site2.bin"
    RX1="$W/out2/site1.bin";  RX2="$W/out1/site2.bin"
    rc1=$(docker wait capwap-sta-sta1)
    rc2=$(docker wait capwap-sta-sta2)
    if [ "$rc1" -ne 0 ] || [ "$rc2" -ne 0 ]; then
        "$ROOT/dev.sh" log
        echo "FAIL: station exit codes sta1=$rc1 sta2=$rc2" >&2
        exit 1
    fi
else
    "$ROOT/dev.sh" up || exit 1
    W="$ROOT/build/test"
    SRC1="$W/data/a.bin"; SRC2="$W/data/b.bin"
    RX1="$W/out2/a.bin";  RX2="$W/out1/b.bin"
    rc=$(docker wait capwap-sta)
    if [ "$rc" -ne 0 ]; then
        docker logs capwap-sta
        echo "FAIL: station container exited with status $rc" >&2
        exit 1
    fi
fi

if cmp -s "$RX1" "$SRC1" && cmp -s "$RX2" "$SRC2"; then
    echo "PASS: sta1 -> sta2 and sta2 -> sta1 files match"
else
    echo "FAIL: received files differ or are missing" >&2
    exit 1
fi
