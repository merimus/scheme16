# Scheme16 Compiler Makefile

GOSH = gosh
CC = gcc
CFLAGS = -Wall

.PHONY: all bootstrap test benchmark clean

all: bootstrap test

bootstrap:
	@python3 tools/bootstrap.py

test: bootstrap
	@./tests/run-all-tests.sh

benchmark: bootstrap
	@./tests/run-benchmarks.sh

clean:
	rm -rf build/
