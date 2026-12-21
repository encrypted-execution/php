#!/bin/bash
# Local test script for symbol scrambling
# Tests the scrambler without full Docker build

set -e

echo "======================================"
echo "  Symbol Scrambling Test"
echo "======================================"
echo

# Create test directory
TEST_DIR="/tmp/php-symbol-test"
rm -rf "$TEST_DIR"
mkdir -p "$TEST_DIR"

echo "Building scrambler..."
cd encrypted-execution/tools/scrambler
go build -o "$TEST_DIR/php-scrambler" .
cd ../../..

echo "✓ Scrambler built"
echo

# Create a test PHP file
cat > "$TEST_DIR/test.php" << 'EOF'
<?php
class TestClass {
    private $value;

    public function __construct($val) {
        $this->value = $val;
    }

    public function getValue() {
        return $this->value;
    }

    public function calculate($a, $b) {
        $result = $a + $b;
        if ($result > 10) {
            return $result * 2;
        } else {
            return $result;
        }
    }

    public function testArray() {
        $arr = [1, 2, 3];
        foreach ($arr as $item) {
            echo $item . "\n";
        }
    }
}

$obj = new TestClass(42);
echo $obj->getValue();
?>
EOF

echo "Created test PHP file"
echo

# Show original file
echo "Original PHP code:"
echo "----------------------------------------"
cat "$TEST_DIR/test.php"
echo "----------------------------------------"
echo

# Create minimal lex and yacc files for testing
mkdir -p "$TEST_DIR/Zend"

# Simplified lex file with just the TOKENS line
cat > "$TEST_DIR/Zend/zend_language_scanner.l" << 'EOF'
TOKENS [;:,.|^&+-/*=%!~$<>?@\[\]{}()]

<ST_IN_SCRIPTING>"class" { return T_CLASS; }
<ST_IN_SCRIPTING>"function" { return T_FUNCTION; }
<ST_IN_SCRIPTING>"return" { return T_RETURN; }
<ST_IN_SCRIPTING>"if" { return T_IF; }
<ST_IN_SCRIPTING>"else" { return T_ELSE; }
<ST_IN_SCRIPTING>"foreach" { return T_FOREACH; }
<ST_IN_SCRIPTING>"as" { return T_AS; }
<ST_IN_SCRIPTING>"echo" { return T_ECHO; }
<ST_IN_SCRIPTING>"new" { return T_NEW; }
<ST_IN_SCRIPTING>"public" { return T_PUBLIC; }
<ST_IN_SCRIPTING>"private" { return T_PRIVATE; }
EOF

# Simplified yacc file
cat > "$TEST_DIR/Zend/zend_language_parser.y" << 'EOF'
%token T_CLASS "class"
%token T_FUNCTION "function"
%token T_RETURN "return"
%token T_IF "if"
%token T_ELSE "else"
%token T_FOREACH "foreach"
%token T_AS "as"
%token T_ECHO "echo"
%token T_NEW "new"
%token T_PUBLIC "public"
%token T_PRIVATE "private"
EOF

echo "Running scrambler with symbol scrambling enabled..."
export PHP_SRC_PATH="$TEST_DIR"
cd "$TEST_DIR"
./php-scrambler --chars

echo "✓ Scrambling complete"
echo

# Show the dictionary
echo "Generated dictionary:"
echo "----------------------------------------"
cat /var/lib/encrypted-execution/token-map.json | python3 -m json.tool
echo "----------------------------------------"
echo

# Show scrambled lex file
echo "Scrambled lex file (excerpt):"
echo "----------------------------------------"
head -20 "$TEST_DIR/Zend/zend_language_scanner.l"
echo "----------------------------------------"
echo

# Transform the PHP file
echo "Transforming PHP file with symbols..."
python3 /Users/archisgore/github/encrypted-execution/php/encrypted-execution/tools/scrambler/transform-php.py \
    "$TEST_DIR/test.php" \
    "$TEST_DIR/test-scrambled.php" \
    /var/lib/encrypted-execution/token-map.json

echo "✓ Transformation complete"
echo

# Show transformed file
echo "Scrambled PHP code:"
echo "----------------------------------------"
cat "$TEST_DIR/test-scrambled.php"
echo "----------------------------------------"
echo

# Analyze the transformation
echo "Transformation analysis:"
echo "----------------------------------------"
echo "Original file size: $(wc -c < "$TEST_DIR/test.php") bytes"
echo "Scrambled file size: $(wc -c < "$TEST_DIR/test-scrambled.php") bytes"
echo

# Count symbol transformations
echo "Symbol transformations detected:"
orig_braces=$(grep -o '{' "$TEST_DIR/test.php" | wc -l)
scram_braces=$(grep -o '{' "$TEST_DIR/test-scrambled.php" | wc -l)
echo "  { (braces): $orig_braces -> $scram_braces"

orig_parens=$(grep -o '(' "$TEST_DIR/test.php" | wc -l)
scram_parens=$(grep -o '(' "$TEST_DIR/test-scrambled.php" | wc -l)
echo "  ( (parens): $orig_parens -> $scram_parens"

orig_semi=$(grep -o ';' "$TEST_DIR/test.php" | wc -l)
scram_semi=$(grep -o ';' "$TEST_DIR/test-scrambled.php" | wc -l)
echo "  ; (semicolon): $orig_semi -> $scram_semi"

echo "----------------------------------------"
echo

# Check if symbols were actually scrambled
if [ "$scram_braces" -ne "$orig_braces" ] || [ "$scram_parens" -ne "$orig_parens" ] || [ "$scram_semi" -ne "$orig_semi" ]; then
    echo "✓ SUCCESS: Symbols were scrambled!"
else
    echo "⚠ WARNING: Symbol counts unchanged - scrambling may not be working"
fi

echo
echo "Test files saved in: $TEST_DIR"
echo "Dictionary saved in: /var/lib/encrypted-execution/token-map.json"
