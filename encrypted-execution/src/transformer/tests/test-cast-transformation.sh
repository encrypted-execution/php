#!/bin/bash
# Test case for type cast transformation

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TRANSFORMER="$SCRIPT_DIR/../token-aware-transformer.php"

# Create test dictionary
TEST_DICT=$(mktemp)
cat > "$TEST_DICT" <<'EOF'
{
  "string": "STR_SCRAMBLED",
  "int": "INT_SCRAMBLED",
  "bool": "BOOL_SCRAMBLED",
  "float": "FLOAT_SCRAMBLED",
  "array": "ARRAY_SCRAMBLED",
  "object": "OBJECT_SCRAMBLED",
  "function": "FUNC_SCRAMBLED",
  "echo": "ECHO_SCRAMBLED"
}
EOF

# Test function
test_transformation() {
    local test_name="$1"
    local input="$2"
    local expected_contains="$3"
    local expected_not_contains="${4:-}"

    local input_file=$(mktemp)
    local output_file=$(mktemp)

    echo "$input" > "$input_file"

    echo -n "Test: $test_name ... "

    if php "$TRANSFORMER" "$input_file" "$output_file" "$TEST_DICT" > /dev/null 2>&1; then
        local result=$(cat "$output_file")

        local failed=0

        # Check expected contains
        if ! echo "$result" | grep -q "$expected_contains"; then
            echo "FAILED"
            echo "  Expected to contain: $expected_contains"
            echo "  Got: $result"
            failed=1
        fi

        # Check expected not contains
        if [ -n "$expected_not_contains" ] && echo "$result" | grep -q "$expected_not_contains"; then
            echo "FAILED"
            echo "  Should not contain: $expected_not_contains"
            echo "  Got: $result"
            failed=1
        fi

        if [ $failed -eq 0 ]; then
            echo "PASSED"
        fi

        rm -f "$input_file" "$output_file"
        return $failed
    else
        echo "FAILED (transformer error)"
        rm -f "$input_file" "$output_file"
        return 1
    fi
}

echo "Running Type Cast Transformation Tests"
echo "======================================="
echo

PASSED=0
FAILED=0

# Test 1: String cast
if test_transformation "String cast" \
    '<?php $x = (string) $y; ?>' \
    '(STR_SCRAMBLED)' \
    '(string)'; then
    ((PASSED++))
else
    ((FAILED++))
fi

# Test 2: Int cast
if test_transformation "Int cast" \
    '<?php $x = (int) $y; ?>' \
    '(INT_SCRAMBLED)' \
    '(int)'; then
    ((PASSED++))
else
    ((FAILED++))
fi

# Test 3: Bool cast
if test_transformation "Bool cast" \
    '<?php $x = (bool) $y; ?>' \
    '(BOOL_SCRAMBLED)' \
    '(bool)'; then
    ((PASSED++))
else
    ((FAILED++))
fi

# Test 4: Float cast
if test_transformation "Float cast" \
    '<?php $x = (float) $y; ?>' \
    '(FLOAT_SCRAMBLED)' \
    '(float)'; then
    ((PASSED++))
else
    ((FAILED++))
fi

# Test 5: Array cast
if test_transformation "Array cast" \
    '<?php $x = (array) $y; ?>' \
    '(ARRAY_SCRAMBLED)' \
    '(array)'; then
    ((PASSED++))
else
    ((FAILED++))
fi

# Test 6: Object cast
if test_transformation "Object cast" \
    '<?php $x = (object) $y; ?>' \
    '(OBJECT_SCRAMBLED)' \
    '(object)'; then
    ((PASSED++))
else
    ((FAILED++))
fi

# Test 7: Cast in function
if test_transformation "Cast in function" \
    '<?php function test($x) { return (string) $x; } ?>' \
    'FUNC_SCRAMBLED' \
    ''; then
    if test_transformation "Cast in function (check cast)" \
        '<?php function test($x) { return (string) $x; } ?>' \
        '(STR_SCRAMBLED)' \
        '(string)'; then
        ((PASSED++))
    else
        ((FAILED++))
    fi
else
    ((FAILED++))
fi

# Cleanup
rm -f "$TEST_DICT"

echo
echo "======================================="
echo "Results: $PASSED passed, $FAILED failed"

exit $FAILED
