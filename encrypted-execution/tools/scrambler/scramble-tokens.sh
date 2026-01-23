#!/bin/bash
# Token Scrambler for PHP Lex/Yacc Files
# Scrambles PHP tokens in zend_language_scanner.l and zend_language_parser.y
# Copyright (c) 2026 Encrypted Execution

set -euo pipefail

# Configuration
PHP_SRC=${PHP_SRC_PATH:-/usr/src/php}
ZEND_DIR="$PHP_SRC/Zend"
LEX_FILE="$ZEND_DIR/zend_language_scanner.l"
YACC_FILE="$ZEND_DIR/zend_language_parser.y"
DICT_FILE="/var/lib/encrypted-execution/token-map.json"
MIN_LEN=6
MAX_LEN=15

# Ensure dictionary directory exists
mkdir -p "$(dirname "$DICT_FILE")"

# Generate random alphanumeric string
generate_random_token() {
    local length=$((RANDOM % (MAX_LEN - MIN_LEN + 1) + MIN_LEN))
    local result=""
    local chars="abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    for (( i=0; i<$length; i++ )); do
        result="${result}${chars:$((RANDOM % 52)):1}"
    done
    echo "$result"
}

# PHP keywords to scramble (from PHP 8.4)
declare -A TOKEN_MAP
KEYWORDS=(
    "__halt_compiler" "abstract" "and" "array" "as" "break" "callable"
    "case" "catch" "class" "clone" "const" "continue" "declare" "default"
    "die" "do" "echo" "else" "elseif" "empty" "enddeclare" "endfor"
    "endforeach" "endif" "endswitch" "endwhile" "eval" "exit" "extends"
    "final" "finally" "fn" "for" "foreach" "function" "global" "goto"
    "if" "implements" "include" "include_once" "instanceof" "insteadof"
    "interface" "isset" "list" "match" "namespace" "new" "or" "print"
    "private" "protected" "public" "readonly" "require" "require_once"
    "return" "static" "switch" "throw" "trait" "try" "unset" "use"
    "var" "while" "xor" "yield" "yield_from" "enum" "from"
)

# Special operators to scramble
OPERATORS=(
    "==" "===" "!=" "!==" "<>" "<=" ">=" "<=>" "&&" "||" "::" "->"
    "??" "??=" "..." ".=" "+=" "-=" "*=" "/=" "%=" "&=" "|=" "^="
    "<<=" ">>=" "**" "++" "--"
)

echo "Scrambling PHP tokens..."

# Load existing dictionary if it exists
if [ -f "$DICT_FILE" ]; then
    echo "Loading existing token map from $DICT_FILE"
    # Parse JSON dictionary (simple key:value format)
    while IFS=: read -r key value; do
        key=$(echo "$key" | tr -d ' "')
        value=$(echo "$value" | tr -d ' ",')
        [ -n "$key" ] && [ -n "$value" ] && TOKEN_MAP["$key"]="$value"
    done < <(grep -o '"[^"]*":"[^"]*"' "$DICT_FILE" | tr -d '{}')
fi

# Generate new mappings for keywords not in dictionary
for keyword in "${KEYWORDS[@]}"; do
    if [ -z "${TOKEN_MAP[$keyword]:-}" ]; then
        scrambled=$(generate_random_token)
        # Ensure uniqueness
        while [[ " ${TOKEN_MAP[*]} " =~ " ${scrambled} " ]]; do
            scrambled=$(generate_random_token)
        done
        TOKEN_MAP["$keyword"]="$scrambled"
        echo "  $keyword -> $scrambled"
    fi
done

# Save dictionary as JSON
echo "{" > "$DICT_FILE"
first=true
for key in "${!TOKEN_MAP[@]}"; do
    if [ "$first" = true ]; then
        first=false
    else
        echo "," >> "$DICT_FILE"
    fi
    echo -n "  \"$key\": \"${TOKEN_MAP[$key]}\"" >> "$DICT_FILE"
done
echo "" >> "$DICT_FILE"
echo "}" >> "$DICT_FILE"

echo "Token map saved to $DICT_FILE"

# Backup original files
cp "$LEX_FILE" "$LEX_FILE.orig"
cp "$YACC_FILE" "$YACC_FILE.orig"

# Apply token scrambling to lex file
echo "Scrambling $LEX_FILE..."
lex_content=$(<"$LEX_FILE")
for keyword in "${!TOKEN_MAP[@]}"; do
    scrambled="${TOKEN_MAP[$keyword]}"
    # Replace keyword tokens in lex file
    # Match patterns like: "keyword" return T_KEYWORD;
    lex_content=$(echo "$lex_content" | sed -E "s/\"$keyword\"/\"$scrambled\"/g")
done
echo "$lex_content" > "$LEX_FILE"

# Apply token scrambling to yacc file
echo "Scrambling $YACC_FILE..."
yacc_content=$(<"$YACC_FILE")
for keyword in "${!TOKEN_MAP[@]}"; do
    scrambled="${TOKEN_MAP[$keyword]}"
    # Replace keyword in yacc rules
    yacc_content=$(echo "$yacc_content" | sed -E "s/'$keyword'/'$scrambled'/g")
    yacc_content=$(echo "$yacc_content" | sed -E "s/\"$keyword\"/\"$scrambled\"/g")
done
echo "$yacc_content" > "$YACC_FILE"

echo "Token scrambling complete!"
echo "Original files backed up with .orig extension"
