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
    docker network inspect capwap-e2e >/dev/null 2>&1 || docker network create --subnet 172.30.0.0/24 capwap-e2e >/dev/null
    docker run --name capwap-ac --rm -d --network capwap-e2e --ip 172.30.0.10 \
        -v "$(pwd)/build/ac:/app/ac" \
        capwap-ac-runtime \
        /app/ac
elif [ "$1" = "down" ]; then
    docker container stop capwap-ac
elif [ "$1" = "log" ]; then
    docker container logs capwap-ac
elif [ "$1" = "clean" ]; then
    docker container rm -f capwap-ac >/dev/null 2>&1 || true
    if [ -d "$(pwd)/build" ]; then
        docker run --rm -v "$(pwd)/build:/out" --entrypoint sh capwap-ac-runtime -c 'rm -rf /out/*' >/dev/null 2>&1 || true
        rm -rf "$(pwd)/build"
    fi
    docker image rm -f capwap-ac-build capwap-ac-runtime >/dev/null 2>&1 || true
    docker builder prune -f >/dev/null 2>&1 || true
    echo "Removed capwap-ac-build, capwap-ac-runtime, build cache and $(pwd)/build"
else
    echo "Usage: ./image.sh [image|build|up|down|log|clean]"
fi
