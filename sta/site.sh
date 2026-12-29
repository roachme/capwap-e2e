#!/bin/sh
# Runs inside the sta container, which shares the network namespace of a WTP
# container. Bridges the STA tap (sta0) with the WTP tap (wtp0) so STA frames
# reach the WTP and the AC, then runs the station.
set -e

ip link del br0 2>/dev/null || true
ip link del sta0 2>/dev/null || true
ip tuntap add dev sta0 mode tap
ip link add br0 type bridge
ip link set br0 up
ip link set sta0 master br0
ip link set sta0 up

i=0
until ip link show wtp0 >/dev/null 2>&1; do
    i=$((i + 1))
    [ $i -gt 150 ] && { echo "wtp0 never appeared"; exit 1; }
    sleep 0.2
done
ip link set wtp0 master br0
ip link set wtp0 up

r=0
/app/capwap-sta --tap sta0 --mac "$STA_MAC" --peer "$PEER_MAC" \
    --send "/work/data/$SEND" --out "$OUT" --name "$TAG" || r=$?
chown -R "$HOST_UID:$HOST_GID" /work
[ $r -eq 0 ] || exit $r
exec sleep infinity
