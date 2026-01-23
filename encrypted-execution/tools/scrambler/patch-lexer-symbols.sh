#!/bin/bash
# Patch PHP lexer to recognize scrambled symbols as their original tokens
# This allows us to scramble symbols in PHP source files without breaking the parser

set -euo pipefail

DICT_FILE="${1:-/var/lib/encrypted-execution/token-map.json}"
LEX_FILE="${2:-/usr/src/php/Zend/zend_language_scanner.l}"

if [ ! -f "$DICT_FILE" ]; then
    echo "Error: Dictionary file not found: $DICT_FILE"
    exit 1
fi

if [ ! -f "$LEX_FILE" ]; then
    echo "Error: Lexer file not found: $LEX_FILE"
    exit 1
fi

echo "Patching lexer to recognize scrambled symbols..."

# Extract symbol mappings from dictionary
# Format: original -> scrambled
python3 <<'PYTHON_SCRIPT'
import json
import sys
import re

dict_file = sys.argv[1]
lex_file = sys.argv[2]

# Load dictionary
with open(dict_file, 'r') as f:
    dictionary = json.load(f)

# Read lexer file
with open(lex_file, 'r') as f:
    content = f.read()

# Find symbol mappings (single character, not keywords)
symbol_mappings = {}
for original, scrambled in dictionary.items():
    if len(original) == 1 and len(scrambled) == 1 and original != scrambled:
        symbol_mappings[original] = scrambled

print(f"Found {len(symbol_mappings)} symbol mappings")

# For each symbol mapping, add a lexer rule that recognizes the scrambled
# version and returns the original token
#
# Example: if ; -> @, add:
# <ST_IN_SCRIPTING>"@" { return ';'; }
#
# This way, scrambled PHP files work because the lexer maps @ back to ;

for original, scrambled in symbol_mappings.items():
    print(f"  {original} -> {scrambled}")

    # Find the lexer rule for the original symbol
    # Pattern: <ST_IN_SCRIPTING>";" { return ';'; }
    pattern = f'<ST_IN_SCRIPTING>"{re.escape(original)}"'

    if pattern in content:
        # Find the full rule
        rule_start = content.index(pattern)
        rule_end = content.index('}', rule_start) + 1
        original_rule = content[rule_start:rule_end]

        # Create new rule for scrambled symbol that returns original token
        # <ST_IN_SCRIPTING>"@" { return ';'; }
        new_rule = original_rule.replace(f'"{original}"', f'"{scrambled}"', 1)

        # Insert new rule after original rule
        content = content[:rule_end] + '\n' + new_rule + content[rule_end:]

        print(f"    Added rule: {new_rule.strip()}")

# Write modified lexer file
with open(lex_file, 'w') as f:
    f.write(content)

print(f"\nLexer patched successfully: {lex_file}")

PYTHON_SCRIPT "$DICT_FILE" "$LEX_FILE"

echo "Done!"
