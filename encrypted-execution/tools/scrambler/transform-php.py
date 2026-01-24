#!/usr/bin/env python3
"""
Transform PHP source files using token dictionary
Replaces PHP keywords with their scrambled equivalents

Usage: python3 transform-php.py <input-file> <output-file> <dictionary-json>
"""

import json
import re
import sys

def transform_php_section(php_code, dictionary, symbol_dict):
    """Transform a single PHP code section using the dictionary.

    Handles PHP's complex string interpolation:
    - Single-quoted strings: No interpolation, symbols NOT scrambled
    - Double-quoted strings: Variable interpolation supported
      - String interpolation braces {...} are part of PHP's lexer and CANNOT be scrambled
      - They must remain as { and } even in transformed code
      - Other symbols inside/outside interpolation are NOT scrambled (string content)
    """

    # First pass: Transform multi-character keywords (word-boundary safe)
    for original, scrambled in dictionary.items():
        if len(original) > 1:
            pattern = r'\b' + re.escape(original) + r'\b'
            php_code = re.sub(pattern, scrambled, php_code)

    # Second pass: Transform single-character symbols with proper string handling
    if symbol_dict:
        result = []
        in_string = False
        string_char = None
        escaped = False
        i = 0

        while i < len(php_code):
            char = php_code[i]

            # Handle escape sequences
            if escaped:
                result.append(char)
                escaped = False
                i += 1
                continue

            if char == '\\':
                escaped = True
                result.append(char)
                i += 1
                continue

            # Track string boundaries
            if not in_string and (char == '"' or char == "'"):
                in_string = True
                string_char = char
                result.append(char)
                i += 1
                continue
            elif in_string and char == string_char:
                in_string = False
                string_char = None
                result.append(char)
                i += 1
                continue

            # Inside any string (single or double-quoted): DON'T scramble
            # This includes string interpolation syntax in double-quoted strings
            # because {$var} is hard-coded in PHP's lexer and can't be scrambled
            if in_string:
                result.append(char)
                i += 1
                continue

            # Not in string: scramble symbols
            if char in symbol_dict:
                result.append(symbol_dict[char])
            else:
                result.append(char)

            i += 1

        php_code = ''.join(result)

    return php_code

def transform_php_file(input_file, output_file, dict_file):
    """Transform a PHP file using the token dictionary."""

    # Load dictionary
    try:
        with open(dict_file, 'r') as f:
            dictionary = json.load(f)
    except FileNotFoundError:
        print(f"Error: Dictionary file not found: {dict_file}", file=sys.stderr)
        return False
    except json.JSONDecodeError:
        print(f"Error: Invalid JSON in dictionary file", file=sys.stderr)
        return False

    # Read input file
    try:
        with open(input_file, 'r') as f:
            content = f.read()
    except FileNotFoundError:
        print(f"Error: Input file not found: {input_file}", file=sys.stderr)
        return False

    # Prepare symbol dictionary
    symbol_dict = {k: v for k, v in dictionary.items() if len(k) == 1}

    # Split content into PHP and non-PHP sections
    # PHP sections are between <?php...?> or <?...?>
    # We only transform PHP sections, leave HTML/CSS/JS untouched
    php_tag_pattern = r'(<\?(?:php)?)(.*?)(\?>)'
    php_tag_pattern_eof = r'(<\?(?:php)?)(.*?)$'

    result = []
    last_end = 0

    # Find all PHP sections with closing tags
    for match in re.finditer(php_tag_pattern, content, re.DOTALL):
        # Add non-PHP content before this match (HTML/CSS/JS)
        result.append(content[last_end:match.start()])

        # Transform the PHP section
        opening_tag = match.group(1)
        php_code = match.group(2)
        closing_tag = match.group(3)

        transformed_php = transform_php_section(php_code, dictionary, symbol_dict)
        result.append(opening_tag + transformed_php + closing_tag)

        last_end = match.end()

    # Check for PHP section without closing tag (goes to EOF)
    remaining = content[last_end:]
    match_eof = re.match(php_tag_pattern_eof, remaining, re.DOTALL)
    if match_eof:
        # Add any non-PHP content before the opening tag
        result.append(remaining[:match_eof.start()])

        # Transform the PHP section
        opening_tag = match_eof.group(1)
        php_code = match_eof.group(2)

        transformed_php = transform_php_section(php_code, dictionary, symbol_dict)
        result.append(opening_tag + transformed_php)
    else:
        # No more PHP sections, just add remaining content
        result.append(remaining)

    content = ''.join(result)

    # Write output
    try:
        with open(output_file, 'w') as f:
            f.write(content)
    except IOError as e:
        print(f"Error: Could not write to output file: {output_file}", file=sys.stderr)
        print(f"       {e}", file=sys.stderr)
        return False

    print(f"Transformed: {input_file} -> {output_file}")
    return True

if __name__ == '__main__':
    if len(sys.argv) < 4:
        print(f"Usage: {sys.argv[0]} <input-file> <output-file> <dictionary-json>", file=sys.stderr)
        sys.exit(1)

    input_file = sys.argv[1]
    output_file = sys.argv[2]
    dict_file = sys.argv[3]

    success = transform_php_file(input_file, output_file, dict_file)
    sys.exit(0 if success else 1)
