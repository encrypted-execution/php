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
        T_DNUMBER,
        // PHP magic constants - these must never be transformed
        T_DIR,
        T_FILE,
        T_LINE,
        T_CLASS_C,
        T_TRAIT_C,
        T_METHOD_C,
        T_FUNC_C,
        T_NS_C
    ];

    // PHP language keyword token types that should NEVER be transformed
    // These are reserved language keywords
    // Note: Only include tokens that exist in PHP 8.5
    private const KEYWORD_TOKEN_TYPES = [
        T_ABSTRACT, T_ARRAY, T_AS,
        T_BREAK, T_CALLABLE, T_CASE, T_CATCH, T_CLASS, T_CLONE, T_CONST, T_CONTINUE,
        T_DECLARE, T_DEFAULT, T_DO,
        T_ECHO, T_ELSE, T_ELSEIF, T_EMPTY, T_ENDDECLARE, T_ENDFOR, T_ENDFOREACH,
        T_ENDIF, T_ENDSWITCH, T_ENDWHILE, T_ENUM, T_EVAL, T_EXTENDS,
        T_FINAL, T_FINALLY, T_FN, T_FOR, T_FOREACH, T_FUNCTION,
        T_GLOBAL, T_GOTO,
        T_HALT_COMPILER,
        T_IF, T_IMPLEMENTS, T_INCLUDE, T_INCLUDE_ONCE, T_INSTANCEOF, T_INSTEADOF, T_INTERFACE, T_ISSET,
        T_LIST,
        T_LOGICAL_AND, T_LOGICAL_OR, T_LOGICAL_XOR,
        T_MATCH,
        T_NAMESPACE, T_NEW,
        T_PRINT, T_PRIVATE, T_PROTECTED, T_PUBLIC,
        T_READONLY, T_REQUIRE, T_REQUIRE_ONCE, T_RETURN,
        T_STATIC, T_SWITCH,
        T_THROW, T_TRAIT, T_TRY,
        T_UNSET, T_USE,
        T_VAR,
        T_WHILE,
        T_YIELD, T_YIELD_FROM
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
                    // Pattern: function name( or fn()
                    // Walk backwards to find 'function' or 'fn' keyword within last few tokens
                    $foundFunction = false;
                    for ($j = $i - 1; $j >= max(0, $i - 5); $j--) {
                        $lookback = $tokens[$j];
                        if (is_array($lookback) && in_array($lookback[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT])) {
                            continue; // Skip whitespace and comments
                        }
                        if (is_array($lookback)) {
                            $lookbackLower = strtolower($lookback[1]);
                            if ($lookbackLower === 'function' || $lookbackLower === 'fn') {
                                $foundFunction = true;
                                break;
                            }
                            // Stop if we hit something that's not part of function declaration
                            if (!in_array($lookback[0], [T_STRING, T_WHITESPACE])) {
                                break;
                            }
                        }
                    }
                    if ($foundFunction) {
                        $context->inParamList = true;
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

        // Handle type cast tokens (T_STRING_CAST, T_INT_CAST, etc.)
        // These tokens contain both parentheses and type name: "(string)", "(int)", etc.
        if ($this->isCastToken($type)) {
            return $this->transformCast($content);
        }

        // T_STRING is the main token type we need to handle
        // It represents identifiers, class names, function names, and user-defined types
        if ($type === T_STRING) {
            return $this->transformTString($content, $context, $tokens, $i);
        }

        // For ALL other keyword token types, transform them if in dictionary
        // These include T_REQUIRE, T_FUNCTION, T_ECHO, T_IF, T_WHILE, etc.
        if (in_array($type, self::KEYWORD_TOKEN_TYPES)) {
            $lower = strtolower($content);
            if (isset($this->dictionary[$lower])) {
                return $this->dictionary[$lower];
            }
            return $content;
        }

        // For any remaining token types, DO NOT transform
        // This is a safe fallback to prevent transforming unknown token types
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

        // Check if this is a function call (identifier followed by '(')
        // Built-in functions like stripos(), strtolower(), etc. must not be transformed
        if ($this->isFunctionCall($tokens, $i)) {
            return $content;
        }

        // Check if this is a class reference before :: (static access)
        // Identifiers like self, parent, static, ClassName before :: must not be transformed
        $next = $this->getNextMeaningfulToken($tokens, $i);
        if (is_array($next) && ($next[0] === T_DOUBLE_COLON || $next[0] === T_PAAMAYIM_NEKUDOTAYIM)) {
            return $content;
        }

        // Check if this identifier appears after :: (scope resolution operator)
        // Protects: ClassName::class, self::class, static methods/constants/properties
        $prev = $this->getPrevMeaningfulToken($tokens, $i);
        if (is_array($prev) && ($prev[0] === T_DOUBLE_COLON || $prev[0] === T_PAAMAYIM_NEKUDOTAYIM)) {
            return $content;
        }

        // Check if this is a property type declaration (PHP 7.4+)
        if ($this->isPropertyType($tokens, $i)) {
            if (in_array($lower, self::TYPE_NAMES)) {
                return $content;
            }
        }

        // CRITICAL: Don't transform all-uppercase identifiers (constants by convention)
        // WordPress and other apps use OBJECT, ARRAY_A, etc. as constants
        // These should not be transformed even if their lowercase version is in the dictionary
        if (ctype_upper(str_replace('_', '', $content))) {
            return $content;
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

    private function isFunctionCall($tokens, $currentIndex) {
        // Check if next meaningful token is '(' which indicates a function call
        $next = $this->getNextMeaningfulToken($tokens, $currentIndex);
        return $next === '(';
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

    private function getNextMeaningfulToken($tokens, $currentIndex) {
        for ($i = $currentIndex + 1; $i < count($tokens); $i++) {
            $token = $tokens[$i];

            // Skip whitespace and comments
            if (is_array($token) && in_array($token[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT])) {
                continue;
            }

            return $token;
        }

        return null;
    }

    /**
     * Check if a token type is a cast token
     */
    private function isCastToken($type) {
        static $castTokens = null;

        if ($castTokens === null) {
            $castTokens = [];

            // Build list of cast token types that exist in this PHP version
            $possibleCasts = [
                'T_STRING_CAST',
                'T_INT_CAST',
                'T_BOOL_CAST',
                'T_BOOLEAN_CAST',
                'T_DOUBLE_CAST',
                'T_FLOAT_CAST',
                'T_ARRAY_CAST',
                'T_OBJECT_CAST',
                'T_UNSET_CAST',
            ];

            foreach ($possibleCasts as $castName) {
                if (defined($castName)) {
                    $castTokens[] = constant($castName);
                }
            }
        }

        return in_array($type, $castTokens);
    }

    /**
     * Transform a cast token
     * Input format: "(string)" or "(int)" etc.
     * Output format: "(SCRAMBLED_TYPE)" where type is looked up in dictionary
     */
    private function transformCast($content) {
        // Extract the type name from the cast
        // Format is "(typename)" possibly with whitespace
        if (preg_match('/^\(\s*(\w+)\s*\)$/i', $content, $matches)) {
            $typeName = $matches[1];
            $lower = strtolower($typeName);

            // Look up in dictionary
            if (isset($this->dictionary[$lower])) {
                $scrambled = $this->dictionary[$lower];
                // Reconstruct cast with transformed type, preserving whitespace structure
                return preg_replace('/\(\s*\w+\s*\)/i', "($scrambled)", $content);
            }
        }

        // If we can't parse it or it's not in dictionary, return unchanged
        return $content;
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
