#!/bin/bash
# Transform PEAR for scrambled PHP
# Transforms PEAR files using token dictionary after PHP is scrambled
# Copyright (c) 2026 Encrypted Execution

set -euo pipefail

DICT_FILE="/var/lib/encrypted-execution/token-map.json"
TRANSFORM_SCRIPT="/usr/local/bin/transform-php.py"

echo "=================================================="
echo "  Transform PEAR for Scrambled PHP"
echo "=================================================="
echo

# Check if dictionary exists
if [ ! -f "$DICT_FILE" ]; then
    echo "ERROR: Token dictionary not found at $DICT_FILE"
    echo "       Run scrambler first before transforming PEAR"
    exit 1
fi

# Check if transform script exists
if [ ! -f "$TRANSFORM_SCRIPT" ]; then
    echo "ERROR: Transform script not found at $TRANSFORM_SCRIPT"
    exit 1
fi

# Check if PEAR is installed (should be from initial build)
if [ ! -d "/usr/local/lib/php/PEAR" ]; then
    echo "WARNING: PEAR not found - was it installed during initial build?"
    echo "         PEAR may not be available"
fi

# Transform all installed PEAR PHP files
echo "Finding and transforming PEAR files..."
file_count=0

while IFS= read -r pear_file; do
    if [ -f "$pear_file" ]; then
        # Backup original if not already backed up
        if [ ! -f "$pear_file.orig" ]; then
            cp "$pear_file" "$pear_file.orig"
        fi

        # Transform
        echo "  Transforming: $pear_file"
        if python3 "$TRANSFORM_SCRIPT" "$pear_file.orig" "$pear_file" "$DICT_FILE"; then
            ((file_count++))
        else
            echo "    WARNING: Transformation failed for $pear_file"
        fi
    fi
done < <(find /usr/local/lib/php /usr/local/bin -name "*.php" -type f 2>/dev/null)

echo
echo "=================================================="
echo "  PEAR Transformation Complete!"
echo "  Transformed $file_count PHP files"
echo "=================================================="
echo

if [ $file_count -gt 0 ]; then
    echo "PEAR should now work with scrambled PHP"
else
    echo "WARNING: No PEAR files found to transform"
fi

echo "Done!"
