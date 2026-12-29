#!/bin/sh
# Runs inside the sta runtime container: two stations on one bridge exchange
# the files in /work/data and write what they receive to /work/out1 and /work/out2.
set -e

MAC1=02:00:00:00:00:01
MAC2=02:00:00:00:00:02

ip tuntap add dev sta1 mode tap
ip tuntap add dev sta2 mode tap
ip link add br0 type bridge
ip link set br0 up
ip link set sta1 master br0 && ip link set sta1 up
ip link set sta2 master br0 && ip link set sta2 up

/app/capwap-sta --tap sta1 --mac $MAC1 --peer $MAC2 \
    --send /work/data/a.bin --out /work/out1 --name sta1 &
p1=$!
/app/capwap-sta --tap sta2 --mac $MAC2 --peer $MAC1 \
    --send /work/data/b.bin --out /work/out2 --name sta2 &
p2=$!

r=0
wait $p1 || r=1
wait $p2 || r=1
chown -R "$HOST_UID:$HOST_GID" /work
exit $r
