SHELL := /bin/bash

.PHONY: build test test-core test-terminal run app dmg verify

build:
	zig build

test:
	zig build test
	zig build test-core
	zig build test-terminal

test-core:
	zig build test-core

test-terminal:
	zig build test-terminal

run:
	zig build run

app:
	./scripts/build-app.sh

dmg:
	./scripts/build-dmg.sh

verify:
	./scripts/verify-dmg.sh
