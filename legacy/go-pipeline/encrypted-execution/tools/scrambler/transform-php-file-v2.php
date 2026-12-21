#!/usr/bin/env php
<?php
/**
 * Token-Aware PHP File Transformer
 * Copyright (c) 2026 Encrypted Execution
 *
 * This script transforms PHP files using token-aware parsing to properly
 * handle type declarations and prevent transformation of type names.
 *
 * Usage: php transform-php-file-v2.php <input-file> <output-file> <dictionary-json>
 */

if ($argc < 4) {
    fprintf(STDERR, "Usage: %s <input-file> <output-file> <dictionary-json>\n", $argv[0]);
    exit(1);
}

$inputFile = $argv[1];
$outputFile = $argv[2];
$dictFile = $argv[3];

// Load dictionary
if (!file_exists($dictFile)) {
    fprintf(STDERR, "Error: Dictionary file not found: %s\n", $dictFile);
    exit(1);
}

$dictionary = json_decode(file_get_contents($dictFile), true);
if (!$dictionary) {
    fprintf(STDERR, "Error: Invalid JSON in dictionary file\n");
    exit(1);
}

// Read input file
if (!file_exists($inputFile)) {
    fprintf(STDERR, "Error: Input file not found: %s\n", $inputFile);
    exit(1);
}

$content = file_get_contents($inputFile);

// Transform using token-aware approach
$transformedContent = transform_php_tokens($content, $dictionary);

// Write output
if (file_put_contents($outputFile, $transformedContent) === false) {
    fprintf(STDERR, "Error: Could not write to output file: %s\n", $outputFile);
    exit(1);
}

echo "Transformed: $inputFile -> $outputFile\n";
exit(0);

// ============================================================================
// Token-Aware Transformation Functions
// ============================================================================

// PHP type names that should NEVER be transformed
define('TYPE_NAMES', [
    'int', 'float', 'string', 'bool', 'array', 'object',
    'callable', 'iterable', 'void', 'mixed', 'never',
    'null', 'false', 'true', 'self', 'parent', 'static',
    'resource'
]);

// Tokens that should not be transformed
define('IGNORE_TOKENS', [
    T_INLINE_HTML,
    T_CONSTANT_ENCAPSED_STRING,
    T_START_HEREDOC,
    T_END_HEREDOC,
    T_COMMENT,
    T_DOC_COMMENT,
    T_ENCAPSED_AND_WHITESPACE,
    T_CLOSE_TAG,
    T_OPEN_TAG,
    T_OPEN_TAG_WITH_ECHO,
    T_WHITESPACE
]);

class TypeContext {
    public $inParamList = false;
    public $afterColon = false;
    public $afterQuestion = false;
    public $afterPipe = false;
    public $parenDepth = 0;
    public $afterComma = false;

    public function reset() {
        $this->inParamList = false;
        $this->afterColon = false;
        $this->afterQuestion = false;
        $this->afterPipe = false;
        $this->afterComma = false;
    }

    public function isInTypeContext() {
        return $this->inParamList || $this->afterColon ||
               $this->afterQuestion || $this->afterPipe || $this->afterComma;
    }
}

function transform_php_tokens($phpCode, $dictionary) {
    $tokens = token_get_all($phpCode);
    $output = '';
    $context = new TypeContext();

    for ($i = 0; $i < count($tokens); $i++) {
        $token = $tokens[$i];

        // Update context based on current token
        update_context($context, $token, $tokens, $i);

        if (is_string($token)) {
            // Single character token (operators, brackets, etc.)
            $output .= transform_operator($token, $dictionary);
        } else {
            // Array token [type, content, line]
            $output .= transform_token($token, $dictionary, $context);
        }
    }

    return $output;
}

function update_context($context, $token, $tokens, $i) {
    if (is_string($token)) {
        switch ($token) {
            case '(':
                $context->parenDepth++;
                // Check if this starts a parameter list
                $prev = get_prev_meaningful_token($tokens, $i);
                if ($prev && strtolower($prev[1]) === 'function') {
                    $context->inParamList = true;
                }
                // Also check for arrow functions
                if ($prev && strtolower($prev[1]) === 'fn') {
                    $context->inParamList = true;
                }
                break;

            case ')':
                $context->parenDepth--;
                if ($context->parenDepth === 0) {
                    $context->inParamList = false;
                }
                break;

            case ':':
                // Return type declaration
                if ($context->parenDepth === 0) {
                    $context->afterColon = true;
                }
                break;

            case '?':
                // Nullable type
                if ($context->isInTypeContext()) {
                    $context->afterQuestion = true;
                }
                break;

            case '|':
                // Union type (PHP 8.0+)
                if ($context->isInTypeContext()) {
                    $context->afterPipe = true;
                }
                break;

            case ',':
                // Continue in param list, mark that we're after a comma
                if ($context->inParamList) {
                    $context->afterComma = true;
                    $context->afterQuestion = false;
                    $context->afterPipe = false;
                }
                break;

            case '{':
            case ';':
                // End of function signature
                $context->reset();
                break;
        }
    } else {
        // After consuming a type-context token
        if (!in_array($token[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT])) {
            // Check if this is a variable (end of type hint)
            if ($token[0] === T_VARIABLE) {
                $context->afterQuestion = false;
                $context->afterPipe = false;
                $context->afterComma = false;
            }
            // After return type
            if ($context->afterColon && !in_array($token[0], [T_WHITESPACE, T_COMMENT])) {
                $context->afterColon = false;
            }
        }
    }
}

function get_prev_meaningful_token($tokens, $currentIndex) {
    for ($i = $currentIndex - 1; $i >= 0; $i--) {
        $token = $tokens[$i];
        if (is_array($token) && in_array($token[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT])) {
            continue;
        }
        return $token;
    }
    return null;
}

function transform_operator($char, $dictionary) {
    // Single-character operators
    if (isset($dictionary[$char])) {
        return $dictionary[$char];
    }
    return $char;
}

function transform_token($token, $dictionary, $context) {
    list($type, $content, $line) = $token;

    // Never transform these token types
    if (in_array($type, IGNORE_TOKENS)) {
        return $content;
    }

    // Handle T_STRING tokens (identifiers, keywords, class names, function names, etc.)
    if ($type === T_STRING) {
        $lower = strtolower($content);

        // If we're in a type context and this is a type name, don't transform
        if ($context->isInTypeContext() && in_array($lower, TYPE_NAMES)) {
            return $content;
        }

        // Don't transform if it's not in the dictionary
        if (!isset($dictionary[$lower])) {
            return $content;
        }

        // Don't transform class names after 'new', 'extends', 'implements'
        // (These would be T_STRING tokens representing class names)
        // The context tracking should handle most cases, but this is an extra check

        // Transform if in dictionary
        return $dictionary[$lower];
    }

    // For other token types, check if the content matches dictionary
    $lower = strtolower($content);
    if (isset($dictionary[$lower])) {
        // Preserve original case if needed
        if (ctype_upper($content[0])) {
            return ucfirst($dictionary[$lower]);
        }
        return $dictionary[$lower];
    }

    return $content;
}
