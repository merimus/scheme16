# Scheme16 Compiler Makefile

GOSH = gosh
CC = gcc
CFLAGS = -Wall

.PHONY: all test clean

all: test

test:
	@./tests/run-e2e.sh

clean:
	rm -rf build/
