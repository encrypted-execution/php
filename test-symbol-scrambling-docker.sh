#!/bin/bash
# Docker-based test script for symbol scrambling

set -e

echo "======================================"
echo "  Symbol Scrambling Test (Docker)"
echo "======================================"
echo

echo "Original PHP code:"
echo "----------------------------------------"
cat /test/test.php
echo "----------------------------------------"
echo

echo "Running scrambler with symbol scrambling enabled..."
php-scrambler --chars

echo "✓ Scrambling complete"
echo

# Show the dictionary
echo "Generated dictionary:"
echo "----------------------------------------"
python3 -m json.tool /var/lib/encrypted-execution/token-map.json
echo "----------------------------------------"
echo

# Show scrambled lex file
echo "Scrambled lex file (excerpt):"
echo "----------------------------------------"
head -20 /test/Zend/zend_language_scanner.l
echo "----------------------------------------"
echo

# Show scrambled yacc file
echo "Scrambled yacc file (excerpt):"
echo "----------------------------------------"
head -15 /test/Zend/zend_language_parser.y
echo "----------------------------------------"
echo

# Transform the PHP file
echo "Transforming PHP file with symbols..."
/usr/local/bin/token-aware-transformer.php \
    /test/test.php \
    /test/test-scrambled.php \
    /var/lib/encrypted-execution/token-map.json

echo "✓ Transformation complete"
echo

# Show transformed file
echo "Scrambled PHP code:"
echo "----------------------------------------"
cat /test/test-scrambled.php
echo "----------------------------------------"
echo

# Analyze the transformation
echo "Transformation analysis:"
echo "----------------------------------------"
echo "Original file size: $(wc -c < /test/test.php) bytes"
echo "Scrambled file size: $(wc -c < /test/test-scrambled.php) bytes"
echo

# Count symbol transformations
echo "Symbol transformations:"

orig_braces_open=$(grep -o '{' /test/test.php | wc -l)
scram_braces_open=$(grep -o '{' /test/test-scrambled.php | wc -l)
echo "  { (open brace): $orig_braces_open -> $scram_braces_open"

orig_braces_close=$(grep -o '}' /test/test.php | wc -l)
scram_braces_close=$(grep -o '}' /test/test-scrambled.php | wc -l)
echo "  } (close brace): $orig_braces_close -> $scram_braces_close"

orig_parens_open=$(grep -o '(' /test/test.php | wc -l)
scram_parens_open=$(grep -o '(' /test/test-scrambled.php | wc -l)
echo "  ( (open paren): $orig_parens_open -> $scram_parens_open"

orig_parens_close=$(grep -o ')' /test/test.php | wc -l)
scram_parens_close=$(grep -o ')' /test/test-scrambled.php | wc -l)
echo "  ) (close paren): $orig_parens_close -> $scram_parens_close"

orig_brackets_open=$(grep -o '\[' /test/test.php | wc -l)
scram_brackets_open=$(grep -o '\[' /test/test-scrambled.php | wc -l)
echo "  [ (open bracket): $orig_brackets_open -> $scram_brackets_open"

orig_brackets_close=$(grep -o ']' /test/test.php | wc -l)
scram_brackets_close=$(grep -o ']' /test/test-scrambled.php | wc -l)
echo "  ] (close bracket): $orig_brackets_close -> $scram_brackets_close"

orig_semi=$(grep -o ';' /test/test.php | wc -l)
scram_semi=$(grep -o ';' /test/test-scrambled.php | wc -l)
echo "  ; (semicolon): $orig_semi -> $scram_semi"

echo "----------------------------------------"
echo

# Check if symbols were actually scrambled
symbols_changed=0
[ "$scram_braces_open" -ne "$orig_braces_open" ] && symbols_changed=$((symbols_changed + 1))
[ "$scram_parens_open" -ne "$orig_parens_open" ] && symbols_changed=$((symbols_changed + 1))
[ "$scram_semi" -ne "$orig_semi" ] && symbols_changed=$((symbols_changed + 1))
[ "$scram_brackets_open" -ne "$orig_brackets_open" ] && symbols_changed=$((symbols_changed + 1))

if [ $symbols_changed -gt 0 ]; then
    echo "✓ SUCCESS: $symbols_changed symbol types were scrambled!"
    echo
    echo "Symbol scrambling is working correctly."
else
    echo "⚠ WARNING: No symbol changes detected"
    echo
    echo "This could mean:"
    echo "  1. Symbols are not being scrambled (check scrambler)"
    echo "  2. Transformation script is not applying symbol mappings"
    echo "  3. Symbols are being scrambled to themselves (unlikely)"
fi

echo
echo "Test complete!"
