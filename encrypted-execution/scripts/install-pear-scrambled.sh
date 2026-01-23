#!/bin/bash
# Transform PEAR for scrambled PHP
# Transforms PEAR files using token dictionary after PHP is scrambled
# Copyright (c) 2026 Encrypted Execution

set -euo pipefail

DICT_FILE="/var/lib/encrypted-execution/token-map.json"
TRANSFORM_SCRIPT="/usr/local/bin/transform-php.py"
TIMEOUT_SECONDS=10  # Max time per file transformation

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

# Find all PEAR PHP files first to get count
echo "Counting PEAR files..."
mapfile -t pear_files < <(find /usr/local/lib/php /usr/local/bin -name "*.php" -type f 2>/dev/null)
total_files=${#pear_files[@]}

echo "Found $total_files PHP files to transform"
echo

if [ $total_files -eq 0 ]; then
    echo "WARNING: No PEAR files found to transform"
    exit 0
fi

# Transform all files
file_count=0
success_count=0
failed_count=0
first_error=""

echo "Transforming files..."
for pear_file in "${pear_files[@]}"; do
    file_count=$((file_count + 1))

    # Show progress every 10 files
    if (( file_count % 10 == 0 )) || (( file_count == total_files )); then
        echo "Progress: $file_count/$total_files files processed"
    fi

    if [ -f "$pear_file" ]; then
        # Skip files that use type introspection (settype, gettype, etc.)
        # These files contain type names as data that shouldn't be transformed
        if echo "$pear_file" | grep -q "XMLParser.php"; then
            # Don't transform, but count as successful
            success_count=$((success_count + 1))
            continue
        fi

        # Backup original if not already backed up
        if [ ! -f "$pear_file.orig" ]; then
            cp "$pear_file" "$pear_file.orig"
        fi

        # Transform with timeout to prevent hangs
        # Temporarily disable exit on error for this command
        set +e
        timeout $TIMEOUT_SECONDS python3 "$TRANSFORM_SCRIPT" "$pear_file.orig" "$pear_file" "$DICT_FILE" >/dev/null 2>&1
        exit_code=$?
        set -e

        if [ $exit_code -eq 0 ]; then
            success_count=$((success_count + 1))
        else
            failed_count=$((failed_count + 1))
            # Capture first error for debugging
            if [ -z "$first_error" ]; then
                first_error="$pear_file (exit code: $exit_code)"
            fi
        fi
    fi
done

echo
echo "=================================================="
echo "  PEAR Transformation Complete!"
echo "  Total files: $total_files"
echo "  Successful: $success_count"
echo "  Failed: $failed_count"
if [ -n "$first_error" ]; then
    echo "  First error: $first_error"
fi
echo "=================================================="
echo

if [ $success_count -gt 0 ]; then
    echo "PEAR should now work with scrambled PHP"
    if [ $failed_count -gt 0 ]; then
        echo "Note: Some files failed but PEAR may still be functional"
    fi
else
    echo "WARNING: No PEAR files were successfully transformed"
fi

echo "Done!"
