#!/usr/bin/env php
<?php
/**
 * Token-Aware PHP Transformer
 * Copyright (c) 2026 Encrypted Execution
 *
 * This transformer uses PHP's built-in tokenizer to properly parse PHP code
 * and avoid transforming keywords in contexts where they should not be changed,
 * such as type declarations.
 *
 * Usage: php token-aware-transformer.php <input-file> <output-file> <dictionary-json>
 */

if (php_sapi_name() !== 'cli') {
    die("This script must be run from the command line.\n");
}

if ($argc < 4) {
    fprintf(STDERR, "Usage: %s <input-file> <output-file> <dictionary-json>\n", $argv[0]);
    exit(1);
}

$inputFile = $argv[1];
$outputFile = $argv[2];
$dictFile = $argv[3];

try {
    $transformer = new TokenAwareTransformer($dictFile);
    $result = $transformer->transformFile($inputFile, $outputFile);

    if ($result) {
        echo "Successfully transformed: $inputFile -> $outputFile\n";
        exit(0);
    } else {
        fprintf(STDERR, "Error: Transformation failed\n");
        exit(1);
    }
} catch (Exception $e) {
    fprintf(STDERR, "Error: %s\n", $e->getMessage());
    exit(1);
}

/**
 * Token-aware PHP transformer that respects PHP grammar and type declarations
 */
class TokenAwareTransformer {
    private $dictionary = [];

    // PHP built-in type names that should NEVER be transformed
    private const TYPE_NAMES = [
        'int', 'float', 'string', 'bool', 'array', 'object',
        'callable', 'iterable', 'void', 'mixed', 'never',
        'null', 'false', 'true', 'self', 'parent', 'static',
        'resource'
    ];

    // Token types that should never be transformed
    private const IGNORE_TOKEN_TYPES = [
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
        T_WHITESPACE,
        T_NUM_STRING,
        T_LNUMBER,
        T_DNUMBER
    ];

    public function __construct($dictionaryPath) {
        if (!file_exists($dictionaryPath)) {
            throw new Exception("Dictionary file not found: $dictionaryPath");
        }

        $json = file_get_contents($dictionaryPath);
        $this->dictionary = json_decode($json, true);

        if (!is_array($this->dictionary)) {
            throw new Exception("Invalid JSON in dictionary file");
        }
    }

    public function transformFile($inputFile, $outputFile) {
        if (!file_exists($inputFile)) {
            throw new Exception("Input file not found: $inputFile");
        }

        $code = file_get_contents($inputFile);
        $transformed = $this->transform($code);

        $result = file_put_contents($outputFile, $transformed);
        return $result !== false;
    }

    public function transform($phpCode) {
        $tokens = @token_get_all($phpCode);
        if ($tokens === false) {
            throw new Exception("Failed to tokenize PHP code");
        }

        $output = '';
        $context = new TransformContext();

        for ($i = 0; $i < count($tokens); $i++) {
            $token = $tokens[$i];

            // Transform FIRST using current context, THEN update context
            if (is_string($token)) {
                // Single-character token (operator or punctuation)
                $output .= $this->transformChar($token);
            } else {
                // Array token: [type, content, line]
                $output .= $this->transformToken($token, $context, $tokens, $i);
            }

            // Update context AFTER transformation so we use the context correctly
            $this->updateContext($context, $token, $tokens, $i);
        }

        return $output;
    }

    private function updateContext($context, $token, $tokens, $i) {
        if (is_string($token)) {
            switch ($token) {
                case '(':
                    $context->parenDepth++;
                    // Check if this is a function/method parameter list
                    $prev = $this->getPrevMeaningfulToken($tokens, $i);
                    if ($prev !== null && is_array($prev)) {
                        $prevLower = strtolower($prev[1]);
                        if ($prevLower === 'function' || $prevLower === 'fn') {
                            $context->inParamList = true;
                        }
                    }
                    break;

                case ')':
                    $context->parenDepth--;
                    if ($context->parenDepth === 0) {
                        $context->inParamList = false;
                        $context->afterParam = false;
                    }
                    break;

                case ':':
                    // Return type declaration (after closing paren)
                    if ($context->parenDepth === 0) {
                        $context->expectingReturnType = true;
                    }
                    break;

                case '?':
                    // Nullable type indicator
                    if ($context->inTypePosition()) {
                        $context->afterNullable = true;
                    }
                    break;

                case '|':
                    // Union type separator (PHP 8.0+)
                    if ($context->inTypePosition()) {
                        $context->afterUnionPipe = true;
                    }
                    break;

                case '&':
                    // Intersection type separator (PHP 8.1+)
                    if ($context->inTypePosition()) {
                        $context->afterIntersection = true;
                    }
                    break;

                case ',':
                    // Parameter separator
                    if ($context->inParamList) {
                        $context->afterParam = false;
                        $context->afterNullable = false;
                        $context->afterUnionPipe = false;
                    }
                    break;

                case '{':
                case ';':
                    // End of function/method signature
                    $context->reset();
                    break;
            }
        } else {
            $tokenType = $token[0];
            $tokenValue = $token[1];

            // After we see a T_VARIABLE in a param list, we're done with the type
            if ($tokenType === T_VARIABLE && $context->inParamList) {
                $context->afterParam = true;
                $context->afterNullable = false;
                $context->afterUnionPipe = false;
                $context->afterIntersection = false;
            }

            // After we see something after a return type colon, we're done
            if ($context->expectingReturnType && !in_array($tokenType, [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT])) {
                // We've consumed the return type
                $context->expectingReturnType = false;
                $context->afterNullable = false;
                $context->afterUnionPipe = false;
            }
        }
    }

    private function transformChar($char) {
        // Transform single-character operators if in dictionary
        if (isset($this->dictionary[$char])) {
            return $this->dictionary[$char];
        }
        return $char;
    }

    private function transformToken($token, $context, $tokens, $i) {
        list($type, $content) = $token;

        // Never transform these token types
        if (in_array($type, self::IGNORE_TOKEN_TYPES)) {
            return $content;
        }

        // T_STRING is the main token type we need to handle
        // It represents identifiers, keywords, class names, function names, etc.
        if ($type === T_STRING) {
            return $this->transformTString($content, $context, $tokens, $i);
        }

        // Handle T_STATIC specially - it can be used as a keyword OR a type hint
        if ($type === T_STATIC) {
            // If we're in a type position, preserve it
            if ($context->inTypePosition()) {
                return $content;
            }
            // If after 'new', preserve it (refers to static class)
            if ($this->isClassName($tokens, $i)) {
                return $content;
            }
            // Otherwise transform if in dictionary
            $lower = strtolower($content);
            if (isset($this->dictionary[$lower])) {
                return $this->dictionary[$lower];
            }
            return $content;
        }

        // For other token types, transform if the lowercase version is in dictionary
        $lower = strtolower($content);
        if (isset($this->dictionary[$lower])) {
            return $this->dictionary[$lower];
        }

        return $content;
    }

    private function transformTString($content, $context, $tokens, $i) {
        $lower = strtolower($content);

        // CRITICAL: If we're in a type declaration context and this is a type name, DON'T transform
        // This includes self, parent, static when used as type hints
        if ($context->inTypePosition() && in_array($lower, self::TYPE_NAMES)) {
            return $content;
        }

        // Check if this is a class name after 'new', 'extends', 'implements', etc.
        // This also handles 'self', 'parent', 'static' after 'new'
        if ($this->isClassName($tokens, $i)) {
            return $content;
        }

        // Check if this is a function/method name after 'function' keyword
        if ($this->isFunctionName($tokens, $i)) {
            return $content;
        }

        // Check if this is a property type declaration (PHP 7.4+)
        if ($this->isPropertyType($tokens, $i)) {
            if (in_array($lower, self::TYPE_NAMES)) {
                return $content;
            }
        }

        // Transform if in dictionary
        if (isset($this->dictionary[$lower])) {
            return $this->dictionary[$lower];
        }

        // Not in dictionary, return as-is
        return $content;
    }

    private function isClassName($tokens, $currentIndex) {
        $prev = $this->getPrevMeaningfulToken($tokens, $currentIndex);
        if ($prev === null || !is_array($prev)) {
            return false;
        }

        $prevLower = strtolower($prev[1]);

        // After 'new', 'extends', 'implements', 'instanceof'
        if (in_array($prevLower, ['new', 'extends', 'implements', 'instanceof'])) {
            return true;
        }

        // After '::' (static access)
        if ($prev === ':') {
            $prevPrev = $this->getPrevMeaningfulToken($tokens, $currentIndex - 2);
            if ($prevPrev === ':') {
                return true;
            }
        }

        return false;
    }

    private function isFunctionName($tokens, $currentIndex) {
        $prev = $this->getPrevMeaningfulToken($tokens, $currentIndex);
        if ($prev === null || !is_array($prev)) {
            return false;
        }

        $prevLower = strtolower($prev[1]);
        return $prevLower === 'function';
    }

    private function isPropertyType($tokens, $currentIndex) {
        // Check if this is a type in a property declaration
        // Pattern: (public|private|protected|var) [static] [readonly] TYPE $property
        $prev = $this->getPrevMeaningfulToken($tokens, $currentIndex);
        if ($prev === null) {
            return false;
        }

        // If previous is a visibility modifier or static/readonly
        if (is_array($prev)) {
            $prevLower = strtolower($prev[1]);
            if (in_array($prevLower, ['public', 'private', 'protected', 'var', 'static', 'readonly'])) {
                return true;
            }
        }

        // Could also be after another type keyword if nullable (? before type)
        if ($prev === '?') {
            $prevPrev = $this->getPrevMeaningfulToken($tokens, $currentIndex - 2);
            if ($prevPrev !== null && is_array($prevPrev)) {
                $prevPrevLower = strtolower($prevPrev[1]);
                if (in_array($prevPrevLower, ['public', 'private', 'protected', 'var', 'static', 'readonly'])) {
                    return true;
                }
            }
        }

        return false;
    }

    private function getPrevMeaningfulToken($tokens, $currentIndex) {
        for ($i = $currentIndex - 1; $i >= 0; $i--) {
            $token = $tokens[$i];

            // Skip whitespace and comments
            if (is_array($token) && in_array($token[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT])) {
                continue;
            }

            return $token;
        }

        return null;
    }
}

/**
 * Context tracker for transformation
 */
class TransformContext {
    public $parenDepth = 0;
    public $inParamList = false;
    public $afterParam = false;
    public $expectingReturnType = false;
    public $afterNullable = false;
    public $afterUnionPipe = false;
    public $afterIntersection = false;

    public function inTypePosition() {
        // We're in a position where a type name could appear if:
        // 1. We're in a parameter list and haven't seen the variable yet
        // 2. We're expecting a return type
        // 3. We just saw a nullable (?) indicator
        // 4. We just saw a union type pipe (|)
        // 5. We just saw an intersection type ampersand (&)

        return ($this->inParamList && !$this->afterParam) ||
               $this->expectingReturnType ||
               $this->afterNullable ||
               $this->afterUnionPipe ||
               $this->afterIntersection;
    }

    public function reset() {
        $this->parenDepth = 0;
        $this->inParamList = false;
        $this->afterParam = false;
        $this->expectingReturnType = false;
        $this->afterNullable = false;
        $this->afterUnionPipe = false;
        $this->afterIntersection = false;
    }
}
