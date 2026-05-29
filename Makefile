# Scheme16 Compiler Makefile

GOSH = gosh
CC = gcc
CFLAGS = -Wall

.PHONY: all bootstrap test clean

all: bootstrap test

bootstrap:
	@python3 tools/bootstrap.py

test: bootstrap
	@echo "Running E2E tests on host compiler..."
	@./tests/run-e2e.sh
	@echo "Running E2E tests on native bootstrapped compiler..."
	@./tests/run-e2e-bootstrapped.sh
	@echo "Running E2E tests on native JIT REPL..."
	@python3 tests/run-repl-tests.py

clean:
	rm -rf build/
