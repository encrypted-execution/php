#!/usr/bin/env python3
"""
Transform PHP source files using token dictionary
Replaces PHP keywords with their scrambled equivalents

Usage: python3 transform-php.py <input-file> <output-file> <dictionary-json>
"""

import json
import re
import sys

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

    # First pass: Transform multi-character keywords (word-boundary safe)
    for original, scrambled in dictionary.items():
        if len(original) > 1:
            # Use word boundaries to match whole words only
            # This prevents replacing keywords inside variable names or strings
            pattern = r'\b' + re.escape(original) + r'\b'
            content = re.sub(pattern, scrambled, content)

    # Second pass: Transform single-character symbols (NOT inside strings)
    # We need to avoid transforming inside quoted strings
    symbol_dict = {k: v for k, v in dictionary.items() if len(k) == 1}

    if symbol_dict:
        # Split content into code and strings, transform only code parts
        result = []
        in_string = False
        string_char = None
        escaped = False
        i = 0

        while i < len(content):
            char = content[i]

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
            elif in_string and char == string_char:
                in_string = False
                string_char = None
                result.append(char)
            elif not in_string and char in symbol_dict:
                # Transform symbol outside of strings
                result.append(symbol_dict[char])
            else:
                result.append(char)

            i += 1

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
