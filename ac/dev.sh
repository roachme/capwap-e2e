#!/bin/env bash

if [ "$1" = "image" ]; then
    docker build --network=host -f docker/Dockerfile.build -t capwap-ac-build .
    docker build --network=host -f docker/Dockerfile.runtime -t capwap-ac-runtime .
elif [ "$1" = "build" ]; then
    docker run --rm --network=host \
        -v "$(pwd)/capwap-ac:/app/capwap-ac" \
        -v "$(pwd)/build:/app/capwap-ac/build" \
        capwap-ac-build \
        make -C /app/capwap-ac
elif [ "$1" = "up" ]; then
    docker run --name capwap-ac --rm -d --network=host \
        -v "$(pwd)/build/ac:/app/ac" \
        capwap-ac-runtime \
        /app/ac
elif [ "$1" = "down" ]; then
    docker container stop capwap-ac
elif [ "$1" = "log" ]; then
    docker container logs capwap-ac
else
    echo "Usage: ./image.sh [image|build|up|down]"
fi
