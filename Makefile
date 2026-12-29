.PHONY: image build up down clean log sync

sync:
	git submodule update --init --remote --merge

image:
	cd ac && ./dev.sh image
	cd wtp && ./dev.sh image
	cd sta && ./dev.sh image

build:
	cd ac && ./dev.sh build
	cd wtp && ./dev.sh build
	cd sta && ./dev.sh build

up:
	cd ac && ./dev.sh up
	cd wtp && ./dev.sh up 1
	cd wtp && ./dev.sh up 2
	cd sta && ./dev.sh route

down:
	-cd sta && ./dev.sh down
	-cd wtp && ./dev.sh down
	-cd ac && ./dev.sh down

log:
	cd sta && ./dev.sh log

clean: down
	cd sta && ./dev.sh clean
	cd wtp && ./dev.sh clean
	cd ac && ./dev.sh clean
	rm -rf ac/capwap-ac/build
