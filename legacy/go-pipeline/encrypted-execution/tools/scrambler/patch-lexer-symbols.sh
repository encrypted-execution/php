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
python3 - "$DICT_FILE" "$LEX_FILE" <<'EOF'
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

# PHP lexer uses {TOKENS} pattern which matches any token character
# We need to add rules BEFORE that pattern to intercept scrambled symbols
#
# Example: if ; -> ~, add BEFORE the {TOKENS} rule:
# <ST_IN_SCRIPTING>"~" { RETURN_TOKEN(';'); }
#
# This way, scrambled PHP files work because the lexer maps ~ back to ;

# Find the {TOKENS} rule
tokens_pattern = r'<ST_IN_SCRIPTING>\{TOKENS\}\s*\{'
match = re.search(tokens_pattern, content)

if not match:
    print("ERROR: Could not find <ST_IN_SCRIPTING>{{TOKENS}} pattern in lexer!")
    sys.exit(1)

insertion_point = match.start()
print(f"Found {{TOKENS}} rule at position {insertion_point}")

# Find ST_VAR_OFFSET{{TOKENS}} pattern for string interpolation context
var_offset_pattern = r'<ST_VAR_OFFSET>\{TOKENS\}'
var_offset_match = re.search(var_offset_pattern, content)

if not var_offset_match:
    print("WARNING: Could not find <ST_VAR_OFFSET>{{TOKENS}} pattern - string interpolation may not work!")
    var_offset_insertion = None
else:
    var_offset_insertion = var_offset_match.start()
    print(f"Found ST_VAR_OFFSET{{TOKENS}} rule at position {var_offset_insertion}")

# Build rules for all scrambled symbols
in_scripting_rules = []
var_offset_rules = []

for original, scrambled in symbol_mappings.items():
    print(f"  {original} -> {scrambled}")

    # Escape quotes in the character for the rule
    escaped_original = original.replace("'", "\\'")
    escaped_scrambled = scrambled.replace('"', '\\"')

    # Create rule for ST_IN_SCRIPTING
    rule_in_scripting = f'<ST_IN_SCRIPTING>"{escaped_scrambled}" {{\n\tRETURN_TOKEN(\'{escaped_original}\');\n}}\n\n'
    in_scripting_rules.append(rule_in_scripting)

    # Create rule for ST_VAR_OFFSET (for string interpolation)
    rule_var_offset = f'<ST_VAR_OFFSET>"{escaped_scrambled}" {{\n\tRETURN_TOKEN(\'{escaped_original}\');\n}}\n\n'
    var_offset_rules.append(rule_var_offset)

# Insert ST_IN_SCRIPTING rules before ST_IN_SCRIPTING{{TOKENS}}
in_scripting_text = ''.join(in_scripting_rules)
content = content[:insertion_point] + in_scripting_text + content[insertion_point:]

# Adjust var_offset_insertion point if it's after our first insertion
if var_offset_insertion:
    if var_offset_insertion > insertion_point:
        var_offset_insertion += len(in_scripting_text)

    # Insert ST_VAR_OFFSET rules before ST_VAR_OFFSET{{TOKENS}}
    var_offset_text = ''.join(var_offset_rules)
    content = content[:var_offset_insertion] + var_offset_text + content[var_offset_insertion:]

    print(f"Added {len(in_scripting_rules)} rules for ST_IN_SCRIPTING and {len(var_offset_rules)} for ST_VAR_OFFSET")

# Fix the implicit semicolon in ?> tag handling
# The ?> tag provides an implicit semicolon, but the scrambler changed it
# We need to restore it to use the original ';' since we're using pristine parser
print("\nFixing implicit semicolon in ?> tag handler...")
implicit_semi_pattern = r"RETURN_TOKEN\('[^']+'\);  /\* implicit '[^']+' at php-end tag \*/"
match = re.search(implicit_semi_pattern, content)

if match:
    # Replace with original semicolon
    content = re.sub(
        implicit_semi_pattern,
        "RETURN_TOKEN(';');  /* implicit ';' at php-end tag */",
        content
    )
    print("  Restored implicit semicolon to original ';'")
else:
    print("  WARNING: Could not find implicit semicolon pattern")

# Write modified lexer file
with open(lex_file, 'w') as f:
    f.write(content)

print(f"\nLexer patched successfully: {lex_file}")
EOF

echo "Done!"
