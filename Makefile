SHELL := /bin/bash

.PHONY: build test run app dmg verify signing-status clean

build:
	swift build

test:
	./scripts/check-native.sh

run:
	swift run Cluster

app:
	./scripts/macos/build-app.sh

dmg:
	./scripts/macos/build-dmg.sh

verify:
	./scripts/macos/verify-dmg.sh

signing-status:
	./scripts/macos/signing-status.sh

clean:
	swift package clean
