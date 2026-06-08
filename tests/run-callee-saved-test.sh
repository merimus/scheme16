#!/bin/bash
set -e
mkdir -p build
rm -f build/test_fifo
mkfifo build/test_fifo
# Start background writer in a subshell
( sleep 5 > build/test_fifo ) &
SLEEP_PID=$!

echo "[Shell] Starting reader program..."
# Run test program with adequate old gen size
SCHEME16_OLD_GEN_SIZE=67108864 ./build/test-callee-saved-bug < build/test_fifo

# Clean up
kill $SLEEP_PID 2>/dev/null || true
rm -f build/test_fifo
echo "[Shell] Done."
