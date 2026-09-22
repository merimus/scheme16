#!/usr/bin/env bash
export COMPILER=${COMPILER:-./build/stage3}
exec ./tests/run-e2e.sh "$@"
