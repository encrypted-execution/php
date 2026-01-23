#!/bin/bash
# Build script for PHP Token Scrambler
# Copyright (c) 2026 Encrypted Execution

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUTPUT_BIN="${SCRIPT_DIR}/php-scrambler"

echo "Building PHP Token Scrambler..."

cd "$SCRIPT_DIR"

# Build the Go binary
go build -o "$OUTPUT_BIN" \
    scrambler.go \
    dictionaryHandler.go \
    randomizeString.go

echo "Build complete: $OUTPUT_BIN"
echo "Usage: PHP_SRC_PATH=/path/to/php/src $OUTPUT_BIN [--dict=/path/to/dict.json] [--chars=true]"
