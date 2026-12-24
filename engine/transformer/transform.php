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

// Directory mode: transform every .php file under a tree, in place. One PHP
// process for the whole tree (WordPress is ~2000 files). An optional
// comma-separated extension list overrides the default "php" (e.g. "php,inc").
//   transform.php --dir <root> <dictionary-json> [<extensions>]
if ($argc >= 4 && $argv[1] === '--dir') {
    $root = $argv[2];
    $dictFile = $argv[3];
    $exts = array_map('strtolower', explode(',', $argv[4] ?? 'php'));
    $transformer = new TokenAwareTransformer($dictFile);
    $ok = 0; $fail = 0; $failed = [];
    $it = new RecursiveIteratorIterator(
        new RecursiveDirectoryIterator($root, FilesystemIterator::SKIP_DOTS));
    foreach ($it as $fileInfo) {
        // never through a symlink: it may point out of the tree (EE_APP_EXCLUDE
        // links to the original, mounted source), which must stay untouched
        if ($fileInfo->isLink() || !$fileInfo->isFile() || !in_array(strtolower($fileInfo->getExtension()), $exts, true)) {
            continue;
        }
        $path = $fileInfo->getPathname();
        try {
            if ($transformer->transformFile($path, $path)) {
                $ok++;
            } else {
                $fail++; $failed[] = $path;
            }
        } catch (Throwable $e) {
            $fail++; $failed[] = $path . ' (' . $e->getMessage() . ')';
        }
    }
    fprintf(STDERR, "Transformed %d PHP file(s), %d failure(s)\n", $ok, $fail);
    foreach (array_slice($failed, 0, 50) as $f) {
        fprintf(STDERR, "  FAILED: %s\n", $f);
    }
    exit($fail === 0 ? 0 : 1);
}

if ($argc < 4) {
    fprintf(STDERR, "Usage: %s <input-file> <output-file> <dictionary-json>\n", $argv[0]);
    fprintf(STDERR, "   or: %s --dir <root-dir> <dictionary-json>\n", $argv[0]);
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
    // true when the current source was tokenized with TOKEN_PARSE
    private $parsed = true;
    private $structured = true;
    private $tagBreaks = [];    // open tags given a newline (see transformToken)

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
        // String-interpolation openers: the '{' of "{$x}" and '${' of "${x}" are
        // recognised by dedicated string-lexer-state rules using LITERAL braces,
        // so they must stay literal even when code-block braces are scrambled.
        // (The matching close '}' arrives as a single-char token and IS scrambled
        // to the renamed '}' lexeme, which the renamed rule accepts.)
        T_CURLY_OPEN,
        T_DOLLAR_OPEN_CURLY_BRACES,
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
        T_ENDIF, T_ENDSWITCH, T_ENDWHILE, T_ENUM, T_EVAL, T_EXIT, T_EXTENDS,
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

        return self::writeFile($outputFile, $transformed);
    }

    // Rewrite an existing file in place, opened WITHOUT O_CREAT. With the
    // kernel's fs.protected_regular (on by default on many distributions,
    // e.g. the GitHub arm64 runners), an O_CREAT open of an existing file in
    // a world-writable sticky directory is refused with EACCES, even for
    // root, when the file is owned by neither the opener nor the directory's
    // owner. The php image's /var/www/html is 1777 (owned by www-data) and the
    // deep copy keeps that mode, so app files owned by any other uid (docker
    // cp, a bind mount, an unpacked archive) could not be rewritten with
    // file_put_contents. An in-place rewrite also keeps the file's owner and
    // mode. New files are created as before.
    private static function writeFile($path, $data) {
        if (!is_file($path)) {
            return file_put_contents($path, $data) !== false;
        }
        $h = fopen($path, 'r+');                  // O_RDWR: no O_CREAT
        if ($h === false) {
            return false;
        }
        $ok = ftruncate($h, 0);
        for ($off = 0, $len = strlen($data); $ok && $off < $len; $off += $n) {
            $n = fwrite($h, substr($data, $off));
            if ($n === false || $n === 0) {
                $ok = false;
            }
        }
        return fclose($h) && $ok;
    }

    public function transform($phpCode) {
        // Tokenize with TOKEN_PARSE: the vanilla PARSER then re-tags every
        // keyword that is used as an identifier (method/const/property names,
        // named arguments, `Foo::new`, `Foo::class`, `$x->list`, ...) as
        // T_STRING. That is exactly the distinction the dialect needs: a real
        // keyword must be emitted as its scrambled lexeme, while an identifier
        // that merely *spells* a keyword must stay literal (the scrambled
        // lexer, whose keyword rules were renamed, lexes the literal word as a
        // plain T_STRING, so the identifier keeps its real name). Without
        // TOKEN_PARSE the bare lexer reports `function list()` as T_LIST and
        // the method would be silently renamed to the scrambled lexeme.
        // Source that does not parse under vanilla PHP falls back to the bare
        // lexer (its behavior is an error either way).
        $this->parsed = true;
        $this->structured = true;
        try {
            $tokens = @token_get_all($phpCode, TOKEN_PARSE);
        } catch (\Throwable $e) {
            $this->parsed = false;
            // A CompileError raised by a parser action (e.g. `static` on a
            // parameter, nested __halt_compiler) means the statement structure
            // did parse: the grammar rewrite still applies, so the dialect
            // reports the same compile error vanilla PHP does.
            $this->structured = !($e instanceof \ParseError);
            $tokens = @token_get_all($phpCode);
        }
        if ($tokens === false) {
            throw new Exception("Failed to tokenize PHP code");
        }

        // Lexical pass: the dialect spelling of every token, in source order.
        $out = [];
        $this->tagBreaks = [];
        $context = new TransformContext();

        for ($i = 0; $i < count($tokens); $i++) {
            $token = $tokens[$i];

            // Transform FIRST using current context, THEN update context
            if (is_string($token)) {
                // Single-character token (operator or punctuation). Inside
                // *simple* string interpolation ("$a[-1]", "$a[0]") the
                // `[`, `-`, `]` are lexed by the string sub-lexer with their
                // LITERAL spelling, so they must not be scrambled.
                $out[] = $context->inSimpleInterp()
                    ? $token : $this->transformChar($token);
            } else {
                // Array token: [type, content, line]
                $out[] = $this->transformToken($token, $context, $tokens, $i);
            }

            // Update context AFTER transformation so we use the context correctly
            $this->updateContext($context, $token, $tokens, $i);
        }

        // Grammar pass (opt-in, SCRAMBLE_GRAMMAR): the dialect's statement
        // structure. Only source whose statement structure parses as vanilla
        // PHP is restructured (a syntax error is an error under either
        // grammar; only its message differs).
        $grammar = $this->grammarChoice();
        if ($grammar && ($this->parsed || $this->structured)) {
            try {
                return (new GrammarRewriter($tokens, $out, $grammar, $this->dictionary[';'] ?? ';'))->rewrite();
            } catch (GrammarRewriteError $e) {
                fprintf(STDERR, "grammar: %s (file left in vanilla statement order: it will not parse)\n", $e->getMessage());
            }
        }
        return implode('', $this->lineFix($tokens, $out));
    }

    /** The dialect's grammar choices ("@grammar.<construct>" => variant). */
    private function grammarChoice(): array {
        $g = [];
        foreach ($this->dictionary as $k => $v) {
            if (strncmp($k, '@grammar.', 9) === 0) {
                $g[substr($k, 9)] = $v;
            }
        }
        return $g;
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
                    $context->push('brace');
                    // End of function/method signature
                    $context->reset();
                    break;

                case ';':
                    // End of function/method signature
                    $context->reset();
                    break;

                case '"':
                case '`':
                    // Interpolating string delimiters. Complex interpolation
                    // openers {$ / ${ arrive as ARRAY tokens, so a bare quote
                    // either closes the innermost string or opens a new one
                    // (e.g. a string nested inside "{$a["$k"]}").
                    if ($context->top() === $token) {
                        $context->pop();
                    } else {
                        $context->push($token);
                    }
                    break;

                case '}':
                    // Closes a code block or a {$...}/${...} interpolation.
                    $context->pop();
                    break;
            }
        } else {
            $tokenType = $token[0];
            $tokenValue = $token[1];

            // String-interpolation state (see TransformContext::inSimpleInterp).
            if ($tokenType === T_START_HEREDOC) {
                $context->push('<<<');
            } elseif ($tokenType === T_END_HEREDOC) {
                $context->pop();
            } elseif ($tokenType === T_CURLY_OPEN
                    || $tokenType === T_DOLLAR_OPEN_CURLY_BRACES) {
                // `{$` / `${` begin a full-scripting code block inside the string.
                $context->push('interp');
            }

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

    /** Token $i is followed, on the same line, by a comment (blanks between). */
    private function commentFollows(array $tokens, int $i): bool {
        for ($j = $i + 1; $j < count($tokens); $j++) {
            $t = $tokens[$j];
            if (!is_array($t)) { return false; }
            if ($t[0] === T_COMMENT || $t[0] === T_DOC_COMMENT) { return true; }
            if ($t[0] !== T_WHITESPACE || strpbrk($t[1], "\r\n") !== false) { return false; }
        }
        return false;
    }

    /**
     * Grammar off: after each open tag that got a newline (tagBreaks), a line
     * directive before the next token that is not whitespace or a comment
     * (or at end of file) puts the scanner back on the original line.
     * (Grammar on: GrammarRewriter::emit() does this for every drift.)
     */
    private function lineFix(array $tokens, array $out): array {
        if (!$this->tagBreaks) { return $out; }
        $n = count($tokens);
        $ln = []; $line = 1;
        foreach ($tokens as $k => $t) {
            $ln[$k] = $line;
            if (is_array($t)) { $line += preg_match_all('/\r\n|\r|\n/', $t[1]); }
        }
        foreach ($this->tagBreaks as $i) {
            for ($j = $i + 1; $j < $n; $j++) {
                $t = $tokens[$j];
                if (!is_array($t) || !in_array($t[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT], true)) { break; }
            }
            if ($j < $n) {
                $out[$j] = '/*@line ' . $ln[$j] . '*/' . $out[$j];
            } else {
                $out[$n - 1] .= '/*@line ' . $line . '*/';
            }
        }
        return $out;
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

        // Syntax factor: PHP open/close tags. The token content carries trailing
        // whitespace (e.g. "<?php\n"); rewrite only the tag marker, preserving
        // the rest so output spacing is byte-identical.
        // Open tags are only in the map with SCRAMBLE_OPEN_TAG (opt-in). Every
        // spelling maps to the dialect's tag: `<?php` (any case, followed by
        // the one blank/newline the token includes, or by end of file) and
        // the short `<?` (token text exactly "<?", with short_open_tag on;
        // the dialect's tag rule does not need a blank after it). `<?=` maps
        // to the dialect's echo tag.
        if ($type === T_OPEN_TAG && isset($this->dictionary['<?php'])) {
            if (strncasecmp($content, '<?php', 5) === 0) {
                // `<?php /* Plugin Name: X */`: WordPress' get_file_data()
                // finds a header after a vanilla `<?php` on its line, not
                // after the dialect's tag. Put the comment on its own line;
                // transform() restores the line numbers (lineFix()).
                if (in_array(substr($content, 5), [' ', "\t"], true) && $this->commentFollows($tokens, $i)) {
                    $this->tagBreaks[] = $i;
                    return $this->dictionary['<?php'] . "\n";
                }
                return $this->dictionary['<?php'] . substr($content, 5);
            }
            if (strncmp($content, '<?', 2) === 0) {
                return $this->dictionary['<?php'] . substr($content, 2);
            }
        }
        if ($type === T_OPEN_TAG_WITH_ECHO && isset($this->dictionary['<?='])
                && strncmp($content, '<?=', 3) === 0) {
            return $this->dictionary['<?='] . substr($content, 3);
        }
        if ($type === T_CLOSE_TAG && isset($this->dictionary['?>'])
                && strncmp($content, '?>', 2) === 0) {
            return $this->dictionary['?>'] . substr($content, 2);
        }

        // One-line comments (`//` or `#`) are terminated by the Zend scanner at a
        // PHP close tag via a HARD-CODED check in C (NOTE: the literal close-tag
        // sequence is deliberately avoided in this very comment). When the close
        // tag is scrambled (syntax factor, e.g. it becomes `^,`), that hard-coded
        // check no longer fires, so `// text ^,` would swallow the scrambled close
        // tag and leave the lexer stuck in script mode. token_get_all marks this
        // exact case: a `//` / `#` line comment whose text does NOT end in a
        // newline is always immediately followed by a close tag (a normal line
        // comment includes its terminating newline). Append a newline so the
        // comment ends cleanly and the scrambled close tag lexes next. (Block
        // comments end at their own delimiter, never at a close tag, so they are
        // unaffected and excluded here.)
        // Rewritten as an equivalent BLOCK comment rather than by appending a
        // newline, so every following line keeps its line number (__LINE__,
        // error messages, backtraces). `*` `/` inside the text is broken up so it
        // cannot end the block comment early.
        if ($type === T_COMMENT && isset($this->dictionary['?>'])
                && (strncmp($content, '//', 2) === 0 || $content[0] === '#')
                && !preg_match('/[\r\n]$/', $content)) {
            $body = ltrim(substr($content, $content[0] === '#' ? 1 : 2));
            return '/* ' . str_replace('*/', '* /', $body) . ' */';
        }

        // Inside *simple* string interpolation ("$obj->prop") the `->` is matched
        // by the Zend string sub-lexer (ST_DOUBLE_QUOTES / heredoc) with a LITERAL
        // `->`, NOT the renamed ST_IN_SCRIPTING operator rule. Scrambling it there
        // breaks interpolation (e.g. "$wpdb->options" -> "$wpdb~~options", which
        // stringifies the object and fatals). Complex interpolation ("{$obj->m()}")
        // runs in full scripting mode (inside the {$...} block), where `->` IS the
        // renamed operator and must be scrambled, so this guard excludes it.
        // The same holds for EVERY token of a simple interpolation: `?->`, the
        // `[` `-` `]` of "$a[-1]", and a bare-word key ("$a[list]" must not
        // become "$a[<scrambled list>]", which would silently read another key).
        if ($context->inSimpleInterp()) {
            return $content;
        }

        // Never transform these token types
        if (in_array($type, self::IGNORE_TOKEN_TYPES)) {
            return $content;
        }

        // Type cast tokens: "(int)", "(array)", "(unset)", etc. The scanner
        // matches casts by their LITERAL type name (dedicated rules), so casts
        // must stay literal in source even when the type word is also a scrambled
        // keyword (e.g. `array`, `unset`). Leaving them unchanged is correct;
        // scrambling the inner word produced "(bc2f7l46c)" which the parser read
        // as (array-construct) and rejected.
        if ($this->isCastToken($type)) {
            return $content;
        }

        // The `::class` magic constant is resolved by the Zend compiler via the
        // literal member-name string "class" (case-insensitive), NOT the token
        // type. `self::class` / `Foo::class` tokenize the `class` as T_CLASS, so
        // the keyword branch below would scramble it to e.g. `teaq5bptl1t` and the
        // compiler, no longer seeing "class", would treat it as an undefined class
        // constant. Leave it literal: after `::` the renamed scanner lexes the
        // literal word `class` as a plain identifier and the compiler's string
        // check still fires the magic constant. (The T_STRING form of member
        // names after `::` is already guarded inside transformTString.)
        if ($type === T_CLASS) {
            $prev = $this->getPrevMeaningfulToken($tokens, $i);
            if (is_array($prev) && ($prev[0] === T_DOUBLE_COLON
                    || $prev[0] === T_PAAMAYIM_NEKUDOTAYIM)) {
                return $content;
            }
        }

        // T_STRING is the main token type we need to handle
        // It represents identifiers, class names, function names, and user-defined types
        // With TOKEN_PARSE (see transform()), a T_STRING is by definition an
        // identifier, never a keyword, so it is always emitted literally.
        if ($type === T_STRING) {
            if ($this->parsed) {
                return $content;
            }
            return $this->transformTString($content, $context, $tokens, $i);
        }

        // PHP 8.4+ asymmetric-visibility modifiers are single tokens whose
        // text includes the parentheses (`private(set)`), so they are mapped as
        // a whole (the scrambler renames the whole rule). Guarded so this file
        // still runs on PHP versions without these tokens.
        if (defined('T_PUBLIC_SET')
                && ($type === T_PUBLIC_SET || $type === T_PROTECTED_SET || $type === T_PRIVATE_SET)) {
            $lower = strtolower($content);
            return $this->dictionary[$lower] ?? $content;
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

        // Multi-character operator tokens (->, ?->, ::, ===, !==, =>, &&, ||,
        // +=, <<, **, ... ) arrive as array tokens whose content is pure
        // punctuation. The scanner renamed these rules, so we map by exact
        // content. Keying on "pure punctuation + present in dictionary" is
        // version-robust (no need to enumerate ~35 T_* constants) and cannot
        // touch identifiers, keywords, strings or whitespace: those are either
        // handled above or ignored, and never match /^[^\w\s]+$/.
        if (preg_match('/^[^\w\s]+$/', $content) && isset($this->dictionary[$content])) {
            return $this->dictionary[$content];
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

        // Member access: an identifier right after -> or ?-> is always a
        // property/method name, never a language keyword, so it must not be
        // scrambled even when it collides with a keyword (e.g. $obj->list).
        // (Method *calls* are also caught by isFunctionCall, but bare property
        // reads like $this->count need this guard too.)
        if (is_array($prev) &&
            ($prev[0] === T_OBJECT_OPERATOR ||
             (defined('T_NULLSAFE_OBJECT_OPERATOR') && $prev[0] === T_NULLSAFE_OBJECT_OPERATOR))) {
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

    // String-interpolation tracking. Inside a double-quoted string or heredoc,
    // *simple* interpolation ("$obj->prop", "$arr[i]") is lexed by the string
    // sub-lexer with LITERAL `->` / `[` `]`, so those must not be scrambled.
    // *Complex* interpolation ("{$obj->m()}", "${x}") runs in full scripting mode
    // where those ARE the renamed rules and must be scrambled.
    // Tracked as a stack of open nesting constructs: '"' / '`' (interpolating string),
    // '<<<' (heredoc/nowdoc), 'interp' ({$ / ${ code block inside a string)
    // and 'brace' (ordinary { } code block). The top tells whether the current
    // token is in a string body (simple interpolation) or in code.
    private $stack = [];

    public function push($kind) { $this->stack[] = $kind; }
    public function pop() { array_pop($this->stack); }
    public function top() { return $this->stack ? end($this->stack) : null; }

    public function inSimpleInterp() {
        $top = $this->top();
        return $top === '"' || $top === '`' || $top === '<<<';
    }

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

class GrammarRewriteError extends Exception {}

/**
 * Grammar pass: rewrites vanilla statement structure into the dialect's
 * (`@grammar.<construct>` entries of the token map, see
 * engine/docs/grammar-scrambling.md).
 *
 * A structural rewriter over the token stream: a recursive-descent parser
 * for PHP's STATEMENT level (expressions are skipped with bracket matching,
 * but walked for the expression-level constructs: closures, match, anonymous
 * classes) finds each construct's components (keyword, condition, body,
 * ...) as token ranges, and emits them in the dialect's order. Every token
 * keeps its text (as mapped by the lexical pass), so comments, doc comments,
 * heredocs and inline HTML are untouched; the trivia between components stays
 * in place (positional). Two adjustments keep the program identical:
 *
 *  - lines: before a token whose line no longer matches its original line
 *    (because something before it moved), a line directive `/*@line N*\/`
 *    resets the scanner's line counter (the dialect's scanner implements it;
 *    vanilla PHP sees a comment). __LINE__, errors, backtraces, the AST's and
 *    the opcodes' line numbers are those of the original file.
 *  - lexer mode: a component that ends in HTML mode (its last statement is
 *    `?>` or inline HTML) carries the following open tag with it; a moved
 *    statement terminated by `?>` + HTML is terminated by `;` instead and the
 *    `?>` follows the construct (an extra empty statement, no opcode).
 */
final class GrammarRewriter
{
    private array $id = [];     // token id: int (T_*) or the char
    private array $o = [];      // dialect text (lexical pass)
    private array $ln = [];     // original start line
    private array $m = [];      // matching bracket / quote / heredoc
    private array $nod = [];    // true: no directive may precede this token
    private array $tv = [];     // true: trivia (whitespace, comments, open tag)
    private array $nlo = [];    // newlines in the dialect text of the token
    private int $n;
    private array $g;
    private string $semi;
    private int $halt;          // index of __halt_compiler (or n)

    public function __construct(array $tokens, array $out, array $grammar, string $semi)
    {
        $this->n = $n = count($tokens);
        $this->o = $out;
        $this->g = $grammar;
        $this->semi = $semi;
        // (local arrays: property writes in the per-token loops are slow)
        $id = []; $ln = []; $nod = []; $m = []; $tv = []; $nlo = [];
        $line = 1;
        foreach ($tokens as $k => $t) {
            $ln[$k] = $line;
            if (is_array($t)) {
                $id[$k] = $i = $t[0];
                $line += self::nl($t[1]);
                $nlo[$k] = self::nl($out[$k]);
                $tv[$k] = $i === T_WHITESPACE || $i === T_COMMENT || $i === T_DOC_COMMENT || $i === T_OPEN_TAG;
            } else {
                $id[$k] = $t;     // a single character, never a newline
                $nlo[$k] = 0;
                $tv[$k] = false;
            }
        }
        $halt = $n;
        // brackets, quotes, heredocs; tokens inside strings (and HTML-mode
        // tokens) can never be preceded by a directive
        $stack = [];
        $instr = 0;
        for ($k = 0; $k < $n; $k++) {
            $t = $id[$k];
            if ($t === T_HALT_COMPILER) { $halt = $k; }
            $nod[$k] = $instr > 0 || $t === T_INLINE_HTML || $t === T_OPEN_TAG
                || $t === T_OPEN_TAG_WITH_ECHO || $k > $halt + 3;
            if (is_string($t)) {
                if ($t === '(' || $t === '[' || $t === '{') {
                    $stack[] = $k;
                } elseif ($t === ')' || $t === ']' || $t === '}') {
                    if (!$stack) { throw new GrammarRewriteError("unbalanced '$t' on line {$ln[$k]}"); }
                    $open = array_pop($stack);
                    $ot = $id[$open];
                    if ($ot === T_CURLY_OPEN || $ot === T_DOLLAR_OPEN_CURLY_BRACES) { $instr++; }
                    $m[$open] = $k; $m[$k] = $open;
                } elseif ($t === '"' || $t === '`') {
                    if ($stack && $id[end($stack)] === $t) {
                        $open = array_pop($stack);
                        $m[$open] = $k; $m[$k] = $open;
                        $instr--; $nod[$k] = true;
                    } else {
                        $stack[] = $k; $instr++;
                    }
                }
            } elseif ($t === T_START_HEREDOC) {
                $stack[] = $k; $instr++;
            } elseif ($t === T_END_HEREDOC) {
                $open = array_pop($stack);
                if ($open === null) { throw new GrammarRewriteError("unbalanced string"); }
                $m[$open] = $k; $m[$k] = $open;
                $instr--; $nod[$k] = true;
            } elseif ($t === T_CURLY_OPEN || $t === T_DOLLAR_OPEN_CURLY_BRACES) {
                $stack[] = $k; $instr--;
            } elseif ($t === T_ATTRIBUTE) {
                $stack[] = $k;
            }
        }
        if ($stack && $halt === $n) {
            throw new GrammarRewriteError("unbalanced brackets");
        }
        $this->id = $id; $this->ln = $ln; $this->nod = $nod; $this->m = $m; $this->halt = $halt;
        $this->tv = $tv; $this->nlo = $nlo;
    }

    private static function nl(string $s): int
    {
        if ($s === '') { return 0; }
        $n = substr_count($s, "\n");
        return strpos($s, "\r") === false ? $n : preg_match_all('/\r\n|\r|\n/', $s);
    }

    // ---------------------------------------------------------------- output

    public function rewrite(): string
    {
        $pieces = [];
        $k = 0;
        // everything up to the end of the token stream (statements at file
        // level); __halt_compiler data is raw
        [$k, $p] = $this->stmtList(0, []);
        array_push($pieces, ...$p);
        for (; $k < $this->n; $k++) { $pieces[] = $k; }
        return $this->emit($pieces);
    }

    /** Pieces -> text, inserting line directives. */
    private function emit(array $pieces): string
    {
        $out = '';
        $vline = 1;
        $force = null;
        $o = $this->o; $tv = $this->tv; $nlo = $this->nlo; $ln = $this->ln; $nod = $this->nod;
        foreach ($pieces as $p) {
            if (is_int($p)) {
                $k = $p; $text = $o[$k]; $nl = $nlo[$k];
            } elseif (is_string($p)) {
                $out .= $p; $vline += self::nl($p);
                continue;
            } elseif (isset($p['line'])) {
                $force = $p['line'];
                continue;
            } else {
                [$k, $text] = $p; $nl = self::nl($text);
            }
            if ($tv[$k]) { $out .= $text; $vline += $nl; continue; }
            $want = $ln[$k];
            if ($force !== null && $this->lineFree($k)) { $want = $force; }
            $force = null;
            if ($vline !== $want && !$nod[$k]) {
                $out .= '/*@line ' . $want . '*/';
                $vline = $want;
            }
            $out .= $text;
            $vline += $nl;
        }
        // end of file in PHP mode: the main script's end line is the line
        // the scanner stops at
        $end = $this->n > 0 ? $this->ln[$this->n - 1] + self::nl($this->o[$this->n - 1]) : 1;
        if ($vline !== $end && $this->n > 0 && !$this->nod[$this->n - 1] && $this->id[$this->n - 1] !== T_CLOSE_TAG
                && $this->halt >= $this->n) {
            $out .= '/*@line ' . $end . '*/';
        }
        return $out;
    }

    /** Token index of a piece (null: raw string or line marker). */
    private function pk($x): ?int
    {
        if (is_int($x)) { return $x; }
        return is_array($x) && isset($x[0]) ? $x[0] : null;
    }

    /** A keyword or punctuation token whose own line the AST never records
     *  (it can stand in for another token's line, see assemble()). */
    private function lineFree(int $k): bool
    {
        $t = $this->id[$k];
        return is_string($t) || in_array($t, [T_IF, T_ELSEIF, T_ELSE, T_WHILE, T_DO, T_FOR, T_FOREACH, T_SWITCH,
            T_MATCH, T_TRY, T_CATCH, T_FINALLY, T_RETURN, T_USE, T_EXTENDS, T_IMPLEMENTS, T_DOUBLE_ARROW], true);
    }

    private function trivia(int $k): bool
    {
        return $this->tv[$k];
    }

    /** First non-trivia index >= $k (n at the end). */
    private function nx(int $k): int
    {
        $n = $this->n;
        while ($k < $n && $this->tv[$k]) { $k++; }
        return $k;
    }

    private function is(int $k, $t): bool
    {
        return $k < $this->n && $this->id[$k] === $t;
    }

    private function expect(int $k, $t): void
    {
        if (!$this->is($k, $t)) {
            $got = $k < $this->n ? (is_int($this->id[$k]) ? token_name($this->id[$k]) : $this->id[$k]) : 'EOF';
            $want = is_int($t) ? token_name($t) : $t;
            throw new GrammarRewriteError("expected $want, got $got on line " . ($this->ln[$k] ?? '?'));
        }
    }

    /** Token indices [$a, $b) as pieces. */
    private function raw(int $a, int $b): array
    {
        return $b > $a ? range($a, $b - 1) : [];
    }

    // ------------------------------------------------------------ statements

    /**
     * Statements from $k until the next meaningful token is one of $stop
     * (or a closing '}', or the end). Returns [index of that token, pieces];
     * trivia before it are included.
     */
    private function stmtList(int $k, array $stop): array
    {
        $p = [];
        while (true) {
            $s = $this->nx($k);
            array_push($p, ...$this->raw($k, $s));
            if ($s >= $this->n || $s >= $this->halt && $s > $this->halt) { return [$s, $p]; }
            $t = $this->id[$s];
            if ($t === '}' || in_array($t, $stop, true)) { return [$s, $p]; }
            [$k, $q] = $this->stmt($s);
            array_push($p, ...$q);
            if ($t === T_HALT_COMPILER) { return [$k, $p]; }
        }
    }

    /** One statement starting at meaningful token $s: [end, pieces]. */
    private function stmt(int $s): array
    {
        $t = $this->id[$s];
        switch ($t) {
            case '{':
                [$e, $p] = $this->stmtList($s + 1, []);
                $this->expect($e, '}');
                return [$e + 1, array_merge([$s], $p, [$e])];
            case T_IF:       return $this->ifStmt($s);
            case T_WHILE:    return $this->whileStmt($s);
            case T_DO:       return $this->doStmt($s);
            case T_FOR:      return $this->loopStmt($s, 'for', T_ENDFOR);
            case T_FOREACH:  return $this->loopStmt($s, 'foreach', T_ENDFOREACH);
            case T_SWITCH:   return $this->switchStmt($s);
            case T_TRY:      return $this->tryStmt($s);
            case T_DECLARE:  return $this->declareStmt($s);
            case T_RETURN:   return $this->returnStmt($s);
            case T_INLINE_HTML:
            case T_CLOSE_TAG:
            case ';':
                return [$s + 1, [$s]];
            case T_HALT_COMPILER:
                // __halt_compiler ( ) ; -- the rest is raw data
                $e = $this->nx($s + 1); $this->expect($e, '(');
                $e = $this->nx($e + 1); $this->expect($e, ')');
                $e = $this->nx($e + 1);
                return [$e + 1, $this->raw($s, $e + 1)];
            case T_NAMESPACE:
                $e = $this->nx($s + 1);
                if (!$this->is($e, T_NS_SEPARATOR)) {        // not namespace\foo()
                    while ($e < $this->n && !$this->is($e, '{') && !$this->is($e, ';') && !$this->is($e, T_CLOSE_TAG)) {
                        $e = $this->nx($e + 1);
                    }
                    if ($this->is($e, '{')) {
                        [$f, $p] = $this->stmtList($e + 1, []);
                        $this->expect($f, '}');
                        return [$f + 1, array_merge($this->raw($s, $e + 1), $p, [$f])];
                    }
                    return [$e + 1, $this->raw($s, $e + 1)];
                }
                break;
            case T_FUNCTION:
                $e = $this->nx($s + 1);
                if ($this->is($e, '&') || $this->is($e, T_AMPERSAND_FOLLOWED_BY_VAR_OR_VARARG)
                        || $this->is($e, T_AMPERSAND_NOT_FOLLOWED_BY_VAR_OR_VARARG)) {
                    $e = $this->nx($e + 1);
                }
                if (!$this->is($e, '(')) {
                    return $this->functionDecl($s, $s, 'function');
                }
                break;
            case T_ABSTRACT: case T_FINAL: case T_READONLY: case T_CLASS:
            case T_INTERFACE: case T_TRAIT: case T_ENUM:
                $e = $s;
                while (in_array($this->id[$e], [T_ABSTRACT, T_FINAL, T_READONLY], true)) { $e = $this->nx($e + 1); }
                if (in_array($this->id[$e], [T_CLASS, T_INTERFACE, T_TRAIT, T_ENUM], true)) {
                    return $this->classDecl($s, $e);
                }
                break;
            case T_ATTRIBUTE:
                // #[...] before a declaration (or before a closure: expression)
                $e = $s;
                while ($this->is($e, T_ATTRIBUTE)) { $e = $this->nx($this->m[$e] + 1); }
                $t2 = $this->id[$e];
                if ($t2 === T_FUNCTION) {
                    $f = $this->nx($e + 1);
                    if ($this->is($f, '&') || $this->is($f, T_AMPERSAND_FOLLOWED_BY_VAR_OR_VARARG)
                            || $this->is($f, T_AMPERSAND_NOT_FOLLOWED_BY_VAR_OR_VARARG)) { $f = $this->nx($f + 1); }
                    if (!$this->is($f, '(')) { return $this->functionDecl($s, $e, 'function'); }
                } elseif (in_array($t2, [T_ABSTRACT, T_FINAL, T_READONLY, T_CLASS, T_INTERFACE, T_TRAIT, T_ENUM], true)) {
                    $f = $e;
                    while (in_array($this->id[$f], [T_ABSTRACT, T_FINAL, T_READONLY], true)) { $f = $this->nx($f + 1); }
                    if (in_array($this->id[$f], [T_CLASS, T_INTERFACE, T_TRAIT, T_ENUM], true)) {
                        return $this->classDecl($s, $f);
                    }
                } elseif ($t2 === T_CONST) {
                    break;
                }
                break;
            case T_STRING:
                // goto label
                $e = $this->nx($s + 1);
                if ($this->is($e, ':')) { return [$e + 1, $this->raw($s, $e + 1)]; }
                break;
        }
        // simple statement: expression / echo / global / static / unset /
        // break / continue / goto / use / const / short echo tag: up to `;` or the close tag
        $e = $this->stmtEnd($s);
        return [$e + 1, $this->expr($s, $e + 1)];
    }

    /** Index of the `;` / `?>` that ends the simple statement starting at $s. */
    private function stmtEnd(int $s): int
    {
        $k = $s;
        while ($k < $this->n) {
            $t = $this->id[$k];
            if ($t === ';' || $t === T_CLOSE_TAG) { return $k; }
            if (isset($this->m[$k]) && $this->m[$k] > $k) { $k = $this->m[$k]; }
            $k++;
        }
        return $this->n - 1;   // end of file without `;` (vanilla parse error)
    }

    /** End of a component that may leave the lexer in HTML mode: carry the
     *  following open tag (and the trivia before it) with it. */
    private function modeEnd(int $e): int
    {
        $last = $e - 1;
        while ($last >= 0 && $this->trivia($last)) { $last--; }
        if ($last < 0 || !in_array($this->id[$last], [T_INLINE_HTML, T_CLOSE_TAG], true)) { return $e; }
        for ($k = $e; $k < $this->n && $this->trivia($k); $k++) {
            if ($this->id[$k] === T_OPEN_TAG) { return $k + 1; }
        }
        return $e;
    }

    /**
     * Assemble a construct: $prefix pieces, then the components
     * [letter, start, end, pieces] (vanilla order, empty ones have
     * start === end) emitted in the dialect's $variant order. The trivia
     * between components stays where it was. Returns [pieces, deferred]:
     * close tags that had to move behind the construct.
     */
    private function assemble(array $prefix, int $prefixEnd, array $comps, string $variant): array
    {
        $brackets = str_ends_with($variant, '[');
        $order = str_split(rtrim($variant, '['));
        $items = array_values(array_filter($comps, fn($c) => $c[1] < $c[2]));
        // gaps: before each non-empty component (positional)
        $gaps = [];
        $prev = $prefixEnd;
        foreach ($items as $c) { $gaps[] = $this->raw($prev, $c[1]); $prev = $c[2]; }
        $byLetter = [];
        foreach ($items as $c) { $byLetter[$c[0]] = $c; }
        $emitted = [];
        foreach ($order as $l) { if (isset($byLetter[$l])) { $emitted[] = $byLetter[$l]; } }
        if (count($emitted) !== count($items)) {
            throw new GrammarRewriteError("variant $variant does not cover the construct");
        }
        $out = $prefix;
        $deferred = [];
        $last = count($emitted) - 1;
        foreach ($emitted as $i => $c) {
            if ($i === 0 && $out) {
                // likewise after the prefix (e.g. `function`, whose line
                // reduction reads one token ahead)
                $f = $this->nx($prefixEnd);
                if ($f < $this->n) { $out[] = ['line' => $this->ln[$f]]; }
            } elseif ($i > 0) {
                // The parser reduces the end of the previous component with
                // the next token as lookahead, and some reductions record
                // CG(zend_lineno) (list nodes, closure/arrow-fn end lines).
                // In vanilla order that lookahead was the component's vanilla
                // follower: the next token stands in for it, so it takes the
                // follower's line (only if it is a keyword or punctuation,
                // see emit()).
                $f = $this->nx($emitted[$i - 1][2]);
                if ($f < $this->n) { $out[] = ['line' => $this->ln[$f]]; }
            }
            $gap = $gaps[$i];
            // a `//` / `#` comment that ended at a close tag (it is the last
            // trivia of the gap) is now followed by another component: make
            // it a block comment (same line count)
            $j = count($gap) - 1;
            if ($j >= 0 && is_int($g = $gap[$j])) {
                if ($this->id[$g] === T_COMMENT && !preg_match('/[\r\n]$/', $this->o[$g])
                        && !str_starts_with($this->o[$g], '/*')) {
                    $txt = $this->o[$g];
                    $body = ltrim(substr($txt, $txt[0] === '#' ? 1 : 2));
                    $gap[$j] = [$g, '/* ' . str_replace('*/', '* /', $body) . ' */'];
                }
            }
            if (!$gap && ($out || $i > 0)) { $gap = [' ']; }
            array_push($out, ...$gap);
            $p = $c[3];
            if ($brackets && in_array($c[0], ['C', 'H', 'P'], true)) {
                $p = $this->bracket($p);
            }
            if ($i < $last) {
                [$p, $d] = $this->detachCloseTag($p);
                array_push($deferred, ...$d);
            }
            array_push($out, ...$p);
        }
        return [$out, $deferred];
    }

    /** `( ... )` component -> `[ ... ]`. */
    private function bracket(array $p): array
    {
        $first = null; $last = null;
        foreach ($p as $j => $x) {
            if (is_int($x) && !$this->trivia($x)) { $first ??= $j; $last = $j; }
        }
        if ($first === null || $this->id[$p[$first]] !== '(' || $this->id[$p[$last]] !== ')') {
            throw new GrammarRewriteError("bracketed component is not parenthesized");
        }
        $p[$first] = [$p[$first], '['];
        $p[$last] = [$p[$last], ']'];
        return $p;
    }

    /** A component that ends with `?>` (then HTML) and is not emitted last:
     *  terminate it with `;`, the `?>` goes behind the construct. */
    private function detachCloseTag(array $p): array
    {
        for ($j = count($p) - 1; $j >= 0; $j--) {
            $x = $p[$j];
            $k = $this->pk($x);
            if ($k === null) { continue; }
            if ($this->id[$k] === T_OPEN_TAG) { return [$p, []]; }   // back in PHP mode
            if ($this->trivia($k)) { continue; }
            if ($this->id[$k] !== T_CLOSE_TAG) { return [$p, []]; }
            $p[$j] = [$k, $this->semi];
            return [$p, [$k]];
        }
        return [$p, []];
    }

    private function variant(string $construct): ?string
    {
        return $this->g[$construct] ?? null;
    }

    /** Statement used as a component: [letter, start, end(mode-safe), pieces]. */
    private function stmtComp(string $l, int $s): array
    {
        [$e, $p] = $this->stmt($s);
        $e2 = $this->modeEnd($e);
        return [$l, $s, $e2, array_merge($p, $this->raw($e, $e2))];
    }

    /** `( ... )` at meaningful $s as a component (expressions walked). */
    private function parenComp(string $l, int $s): array
    {
        $this->expect($s, '(');
        $e = $this->m[$s];
        return [$l, $s, $e + 1, array_merge([$s], $this->expr($s + 1, $e), [$e])];
    }

    private function tokComp(string $l, int $s): array
    {
        return [$l, $s, $s + 1, [$s]];
    }

    /** `: list ENDKW ;` of the alternative syntax, starting at the `:`. */
    private function altBody(int $colon, $endKw): array
    {
        [$e, $p] = $this->stmtList($colon + 1, [$endKw]);
        $this->expect($e, $endKw);
        $semi = $this->nx($e + 1);
        if (!$this->is($semi, ';') && !$this->is($semi, T_CLOSE_TAG)) { $this->expect($semi, ';'); }
        return [$semi + 1, array_merge([$colon], $p, $this->raw($e, $semi + 1))];
    }

    private function ifStmt(int $s): array
    {
        $c = $this->nx($s + 1);
        $after = $this->nx($this->m[$c] + 1);
        if ($this->is($after, ':')) { return $this->altIf($s); }
        $v = $this->variant('if');
        $out = []; $deferred = [];
        $k = $s;
        $prev = $s;     // start of the current part
        while (true) {
            // [ (if|elseif) (cond) statement ]
            $cond = $this->parenComp('C', $this->nx($k + 1));
            $body = $this->stmtComp('B', $this->nx($cond[2]));
            $comps = [$this->tokComp('K', $k), $cond, $body];
            if ($v) {
                [$p, $d] = $this->assemble($this->raw($prev, $k), $k, $comps, $v);
                array_push($deferred, ...$d);
            } else {
                $p = array_merge($this->raw($prev, $k), $this->flat($k, $comps));
            }
            array_push($out, ...$p);
            $end = $body[2];
            $n = $this->nx($end);
            if ($this->is($n, T_ELSEIF)) {
                $prev = $end; $k = $n;
                continue;
            }
            if ($this->is($n, T_ELSE)) {
                $b = $this->stmtComp('B', $this->nx($n + 1));
                array_push($out, ...$this->raw($end, $b[1]), ...$b[3]);
                $end = $b[2];
            }
            array_push($out, ...$deferred);
            return [$end, $out];
        }
    }

    /** Components in vanilla order, without reordering (pieces + gaps). */
    private function flat(int $from, array $comps): array
    {
        $out = [];
        $prev = $from;
        foreach ($comps as $c) {
            if ($c[1] === $c[2]) { continue; }
            array_push($out, ...$this->raw($prev, $c[1]), ...$c[3]);
            $prev = $c[2];
        }
        return $out;
    }

    private function altIf(int $s): array
    {
        $v = $this->variant('altif');
        $out = [];
        $k = $s; $prev = $s;
        while (true) {
            $cond = $this->parenComp('C', $this->nx($k + 1));
            $colon = $this->nx($cond[2]);
            $this->expect($colon, ':');
            [$e, $p] = $this->stmtList($colon + 1, [T_ELSEIF, T_ELSE, T_ENDIF]);
            // the list: from its first statement to the end of its last one
            $ls = $this->nx($colon + 1);
            $le = $e;
            while ($le > $ls && $this->trivia($le - 1)) { $le--; }
            $le = $ls < $le ? $this->modeEnd($le) : $ls;
            $body = ['B', $ls, $le, $ls < $le ? $this->listPieces($colon + 1, $p, $ls, $le) : []];
            $comps = [$this->tokComp('K', $k), $cond, $this->tokComp('O', $colon), $body];
            [$q, $d] = $v ? $this->assemble($this->raw($prev, $k), $k, $comps, $v)
                          : [array_merge($this->raw($prev, $k), $this->flat($k, $comps)), []];
            if ($d) { throw new GrammarRewriteError("close tag inside alternative-syntax if"); }
            array_push($out, ...$q);
            $endPart = $body[1] < $body[2] ? $body[2] : $colon + 1;
            if ($this->is($e, T_ELSEIF)) { $prev = $endPart; $k = $e; continue; }
            if ($this->is($e, T_ELSE)) {
                $colon2 = $this->nx($e + 1);
                $this->expect($colon2, ':');
                [$e2, $p2] = $this->stmtList($colon2 + 1, [T_ENDIF]);
                array_push($out, ...$this->raw($endPart, $colon2 + 1), ...$p2);
                $endPart = $e2; $e = $e2;
            }
            $this->expect($e, T_ENDIF);
            $semi = $this->nx($e + 1);
            array_push($out, ...$this->raw($endPart, $semi + 1));
            return [$semi + 1, $out];
        }
    }

    /**
     * The pieces of a statement list restricted to [$ls, $le): $p covers
     * [$from, end) (leading/trailing trivia included); drop the leading
     * trivia before $ls and stop at $le (trailing trivia up to the open tag
     * belong to the list when it ends in HTML mode).
     */
    private function listPieces(int $from, array $p, int $ls, int $le): array
    {
        $out = [];
        foreach ($p as $x) {
            $k = $this->pk($x);
            if ($k !== null && $k < $ls) { continue; }
            if ($k !== null && $k >= $le) { continue; }
            $out[] = $x;
        }
        // tokens in [$le_original, $le) that stmtList put after the list
        return $out;
    }

    private function whileStmt(int $s): array
    {
        $cond = $this->parenComp('C', $this->nx($s + 1));
        $b = $this->nx($cond[2]);
        if ($this->is($b, ':')) {
            [$e, $p] = $this->altBody($b, T_ENDWHILE);
            $body = ['B', $b, $e, $p];
        } else {
            $body = $this->stmtComp('B', $b);
        }
        return $this->construct('while', $s, [$this->tokComp('K', $s), $cond, $body]);
    }

    /** Assemble a single-rule construct starting at $s. */
    private function construct(string $name, int $s, array $comps): array
    {
        $end = end($comps)[2];
        foreach ($comps as $c) { $end = max($end, $c[2]); }
        $v = $this->variant($name);
        if (!$v) { return [$end, $this->flat($s, $comps)]; }
        [$p, $d] = $this->assemble([], $s, $comps, $v);
        return [$end, array_merge($p, $d)];
    }

    private function doStmt(int $s): array
    {
        $body = $this->stmtComp('B', $this->nx($s + 1));
        $w = $this->nx($body[2]);
        $this->expect($w, T_WHILE);
        $cond = $this->parenComp('C', $this->nx($w + 1));
        $semi = $this->nx($cond[2]);
        if (!$this->is($semi, T_CLOSE_TAG)) { $this->expect($semi, ';'); }
        return $this->construct('do', $s, [$this->tokComp('K', $s), $body, $this->tokComp('W', $w),
            $cond, $this->tokComp('E', $semi)]);
    }

    private function loopStmt(int $s, string $name, $endKw): array
    {
        $h = $this->parenComp('H', $this->nx($s + 1));
        $b = $this->nx($h[2]);
        if ($this->is($b, ':')) {
            [$e, $p] = $this->altBody($b, $endKw);
            $body = ['B', $b, $e, $p];
        } else {
            $body = $this->stmtComp('B', $b);
        }
        return $this->construct($name, $s, [$this->tokComp('K', $s), $h, $body]);
    }

    private function switchStmt(int $s): array
    {
        $cond = $this->parenComp('C', $this->nx($s + 1));
        $b = $this->nx($cond[2]);
        if ($this->is($b, ':')) {
            [$e, $p] = $this->caseList($b + 1, T_ENDSWITCH);
            $this->expect($e, T_ENDSWITCH);
            $semi = $this->nx($e + 1);
            $body = ['L', $b, $semi + 1, array_merge([$b], $p, $this->raw($e, $semi + 1))];
        } else {
            $this->expect($b, '{');
            [$e, $p] = $this->caseList($b + 1, '}');
            $this->expect($e, '}');
            $body = ['L', $b, $e + 1, array_merge([$b], $p, [$e])];
        }
        return $this->construct('switch', $s, [$this->tokComp('K', $s), $cond, $body]);
    }

    /** Body of a switch: statements, with `case expr :|;` / `default :|;` labels. */
    private function caseList(int $k, $end): array
    {
        $p = [];
        while (true) {
            $s = $this->nx($k);
            array_push($p, ...$this->raw($k, $s));
            if ($s >= $this->n || $this->is($s, $end) || $this->is($s, '}')) { return [$s, $p]; }
            if ($this->is($s, T_CASE) || $this->is($s, T_DEFAULT)) {
                $e = $this->caseLabelEnd($s);
                array_push($p, ...$this->expr($s, $e + 1));
                $k = $e + 1;
                continue;
            }
            [$k, $q] = $this->stmt($s);
            array_push($p, ...$q);
        }
    }

    /** The `:` / `;` that ends a case label (a ternary `? :` may be inside). */
    private function caseLabelEnd(int $s): int
    {
        $q = 0;
        for ($k = $s + 1; $k < $this->n; $k++) {
            $t = $this->id[$k];
            if ($t === '?') { $q++; }
            elseif ($t === ':') { if ($q === 0) { return $k; } $q--; }
            elseif ($t === ';' || $t === T_CLOSE_TAG) { return $k; }
            elseif (isset($this->m[$k]) && $this->m[$k] > $k) { $k = $this->m[$k]; }
        }
        throw new GrammarRewriteError("unterminated case label");
    }

    private function tryStmt(int $s): array
    {
        $b = $this->nx($s + 1);
        $this->expect($b, '{');
        $body = $this->blockComp('B', $b);
        // catch clauses (one component), each assembled as a `catch` construct
        $k = $this->nx($body[2]);
        $cs = $k; $ce = $k; $cp = []; $prev = $k;
        while ($this->is($k, T_CATCH)) {
            $cond = $this->parenComp('C', $this->nx($k + 1));
            $cb = $this->blockComp('B', $this->nx($cond[2]));
            $comps = [$this->tokComp('K', $k), $cond, $cb];
            $v = $this->variant('catch');
            $q = $v ? $this->assemble([], $k, $comps, $v)[0] : $this->flat($k, $comps);
            array_push($cp, ...$this->raw($prev, $k), ...$q);
            $ce = $cb[2]; $prev = $ce;
            $k = $this->nx($ce);
        }
        $comps = [$this->tokComp('K', $s), $body, ['L', $cs, $ce, $cp]];
        if ($this->is($k, T_FINALLY)) {
            $fb = $this->blockComp('F', $this->nx($k + 1));
            $comps[] = ['F', $k, $fb[2], array_merge($this->raw($k, $fb[1]), $fb[3])];
        }
        return $this->construct('try', $s, $comps);
    }

    /** `{ statements }` at $s as a component. */
    private function blockComp(string $l, int $s): array
    {
        $this->expect($s, '{');
        [$e, $p] = $this->stmtList($s + 1, []);
        $this->expect($e, '}');
        return [$l, $s, $e + 1, array_merge([$s], $p, [$e])];
    }

    private function declareStmt(int $s): array
    {
        // declare(...) is not restructured (its directives must be applied
        // before the body is lexed); its body is
        $c = $this->nx($s + 1);
        $this->expect($c, '(');
        $b = $this->nx($this->m[$c] + 1);
        $head = $this->raw($s, $b);
        if ($this->is($b, ':')) {
            [$e, $p] = $this->altBody($b, T_ENDDECLARE);
            return [$e, array_merge($head, $p)];
        }
        [$e, $p] = $this->stmt($b);
        return [$e, array_merge($head, $p)];
    }

    private function returnStmt(int $s): array
    {
        $e = $this->stmtEnd($s);
        $x = $this->nx($s + 1);
        $comps = [$this->tokComp('K', $s)];
        if ($x < $e) {
            $xe = $e;
            while ($this->trivia($xe - 1)) { $xe--; }
            $comps[] = ['X', $x, $xe, $this->expr($x, $xe)];
        }
        $comps[] = $this->tokComp('E', $e);
        return $this->construct('return', $s, $comps);
    }

    // ------------------------------------------------------- declarations

    /**
     * function / method declaration: $s = first token (attributes or
     * modifiers), $f = the `function` keyword. Components: P (params),
     * R (return type), B (body: `{...}`, or `;` for an abstract method).
     */
    private function functionDecl(int $s, int $f, string $name): array
    {
        $k = $this->nx($f + 1);
        if (in_array($this->id[$k], ['&', T_AMPERSAND_FOLLOWED_BY_VAR_OR_VARARG, T_AMPERSAND_NOT_FOLLOWED_BY_VAR_OR_VARARG], true)) {
            $k = $this->nx($k + 1);
        }
        $nameTok = $k;
        $po = $this->nx($nameTok + 1);
        $prefix = array_merge($this->attrs($s, $f), $this->raw($f, $po));
        $P = $this->paramsComp($po);
        [$R, $b] = $this->returnTypeComp($P[2]);
        if ($this->is($b, ';')) {
            $B = $this->tokComp('B', $b);
        } else {
            $B = $this->blockComp('B', $b);
        }
        $v = $this->variant($name);
        $comps = [$P, $R, $B];
        if (!$v) { return [$B[2], array_merge($prefix, $this->flat($po, $comps))]; }
        [$p, $d] = $this->assemble($prefix, $po, $comps, $v);
        return [$B[2], array_merge($p, $d)];
    }

    /** Attribute groups from $s up to $f, with closures inside walked. */
    private function attrs(int $s, int $f): array
    {
        return $s < $f ? $this->expr($s, $f) : [];
    }

    /** Parameter list `( ... )` at $s: defaults walked, hooks parsed. */
    private function paramsComp(int $s): array
    {
        $this->expect($s, '(');
        $e = $this->m[$s];
        return ['P', $s, $e + 1, array_merge([$s], $this->expr($s + 1, $e, true), [$e])];
    }

    /** Optional `: type` after $k (exclusive end of the previous part);
     *  returns [component, index of the next meaningful token]. */
    private function returnTypeComp(int $k): array
    {
        $c = $this->nx($k);
        if (!$this->is($c, ':')) { return [['R', $c, $c, []], $c]; }
        $t = $this->nx($c + 1);
        // a type: names, ?, |, &, (...), static, array, callable
        $last = $c;
        while ($t < $this->n) {
            $id = $this->id[$t];
            if ($id === '(') { $last = $this->m[$t]; $t = $this->nx($last + 1); continue; }
            if (in_array($id, [T_STRING, T_NAME_QUALIFIED, T_NAME_FULLY_QUALIFIED, T_NAME_RELATIVE, T_STATIC,
                    T_ARRAY, T_CALLABLE, '?', '|', T_AMPERSAND_NOT_FOLLOWED_BY_VAR_OR_VARARG, '&'], true)) {
                $last = $t; $t = $this->nx($t + 1); continue;
            }
            break;
        }
        return [['R', $c, $last + 1, $this->raw($c, $last + 1)], $t];
    }

    /** Closure at $f (`function`), $s = start incl. `static` / attributes. */
    private function closure(int $s, int $f): array
    {
        $k = $this->nx($f + 1);
        if (in_array($this->id[$k], ['&', T_AMPERSAND_FOLLOWED_BY_VAR_OR_VARARG, T_AMPERSAND_NOT_FOLLOWED_BY_VAR_OR_VARARG], true)) {
            $k = $this->nx($k + 1);
        }
        $prefix = array_merge($this->attrs($s, $f), $this->raw($f, $k));
        $P = $this->paramsComp($k);
        $u = $this->nx($P[2]);
        if ($this->is($u, T_USE)) {
            $uo = $this->nx($u + 1);
            $ue = $this->m[$uo];
            $U = ['U', $u, $ue + 1, $this->raw($u, $ue + 1)];
            $r = $ue + 1;
        } else {
            $U = ['U', $u, $u, []];
            $r = $P[2];
        }
        [$R, $b] = $this->returnTypeComp($r);
        $B = $this->blockComp('B', $b);
        $comps = [$P, $U, $R, $B];
        $v = $this->variant('closure');
        if (!$v) { return [$B[2], array_merge($prefix, $this->flat($k, $comps))]; }
        [$p, $d] = $this->assemble($prefix, $k, $comps, $v);
        if ($d) { throw new GrammarRewriteError("close tag in closure"); }
        return [$B[2], $p];
    }

    /** class / interface / trait / enum declaration; $s = start (attributes,
     *  modifiers), $c = the keyword. */
    private function classDecl(int $s, int $c): array
    {
        $kw = $this->id[$c];
        $nameTok = $this->nx($c + 1);
        $k = $this->nx($nameTok + 1);
        $prefixEnd = $k;
        if ($kw === T_ENUM && $this->is($k, ':')) {
            // backing type stays with the name
            $k = $this->nx($k + 1);
            while (!$this->is($k, '{') && !$this->is($k, T_IMPLEMENTS)) { $k = $this->nx($k + 1); }
            $prefixEnd = $k;
            // trailing trivia back
            while ($this->trivia($prefixEnd - 1)) { $prefixEnd--; }
        }
        $prefix = array_merge($this->attrs($s, $s === $c ? $c : $this->firstNonAttr($s)),
            $this->raw($s === $c ? $c : $this->firstNonAttr($s), $prefixEnd));
        return $this->classTail($prefix, $prefixEnd, $this->nx($prefixEnd), $kw === T_TRAIT);
    }

    private function firstNonAttr(int $s): int
    {
        $k = $s;
        while ($this->is($k, T_ATTRIBUTE)) { $k = $this->nx($this->m[$k] + 1); }
        return $k;
    }

    /** [extends ...] [implements ...] { members } starting at $k. */
    private function classTail(array $prefix, int $prefixEnd, int $k, bool $fixed): array
    {
        $E = ['E', $k, $k, []]; $I = ['I', $k, $k, []];
        while ($this->is($k, T_EXTENDS) || $this->is($k, T_IMPLEMENTS)) {
            $l = $this->is($k, T_EXTENDS) ? 'E' : 'I';
            $e = $this->nx($k + 1);
            $last = $e;
            while (!$this->is($e, '{') && !$this->is($e, T_EXTENDS) && !$this->is($e, T_IMPLEMENTS)) {
                $last = $e; $e = $this->nx($e + 1);
            }
            $comp = [$l, $k, $last + 1, $this->raw($k, $last + 1)];
            if ($l === 'E') { $E = $comp; } else { $I = $comp; }
            $k = $e;
        }
        $this->expect($k, '{');
        [$e, $p] = $this->classBody($k + 1);
        $this->expect($e, '}');
        $B = ['B', $k, $e + 1, array_merge([$k], $p, [$e])];
        $comps = [$E, $I, $B];
        $v = $fixed ? null : $this->variant('class');
        if (!$v) { return [$e + 1, array_merge($prefix, $this->flat($prefixEnd, $comps))]; }
        [$out, $d] = $this->assemble($prefix, $prefixEnd, $comps, $v);
        // a class named `Enum` now ends the declaration (`... extends Enum`):
        // followed by a word, the scanner's `enum` lookahead would lex it as
        // the `enum` keyword. An empty statement after it keeps it a name.
        for ($j = count($out) - 1; $j >= 0; $j--) {
            $x = $out[$j];
            $t = $this->pk($x);
            if ($t === null) { continue; }
            if ($this->trivia($t)) { continue; }
            if ($this->id[$t] === T_STRING && strtolower($this->o[$t]) === 'enum') {
                $out[] = ' ' . $this->semi;
            }
            break;
        }
        return [$e + 1, array_merge($out, $d)];
    }

    /** Class members until the closing `}`. */
    private function classBody(int $k): array
    {
        $p = [];
        while (true) {
            $s = $this->nx($k);
            array_push($p, ...$this->raw($k, $s));
            if ($s >= $this->n || $this->is($s, '}')) { return [$s, $p]; }
            // attributes + modifiers, then function / const / case / use / property
            $j = $s;
            while ($this->is($j, T_ATTRIBUTE)) { $j = $this->nx($this->m[$j] + 1); }
            $mods = [T_PUBLIC, T_PROTECTED, T_PRIVATE, T_STATIC, T_ABSTRACT, T_FINAL, T_READONLY, T_VAR];
            foreach (['T_PUBLIC_SET', 'T_PROTECTED_SET', 'T_PRIVATE_SET'] as $c) { if (defined($c)) { $mods[] = constant($c); } }
            while (in_array($this->id[$j], $mods, true)) { $j = $this->nx($j + 1); }
            if ($this->is($j, T_FUNCTION)) {
                [$k, $q] = $this->functionDecl($s, $j, 'method');
                // functionDecl puts the modifiers in its prefix via attrs():
                // they are plain tokens there
                array_push($p, ...$q);
                continue;
            }
            if ($this->is($j, T_USE)) {
                // trait use: `use A, B;` or `use A { ... }`
                $e = $j;
                while (!$this->is($e, ';') && !$this->is($e, '{')) { $e = $this->nx($e + 1); }
                if ($this->is($e, '{')) { $e = $this->m[$e]; }
                array_push($p, ...$this->raw($s, $e + 1));
                $k = $e + 1;
                continue;
            }
            // const / case / property (possibly with hooks)
            // a `{` after a closure header (constant-expression closures,
            // PHP 8.5) is the closure body, not a property hook list
            // (likewise a dynamic fetch `::{expr}` / `->{expr}` / `${expr}`)
            $e = $j;
            $fn = false;
            $prev = null;
            while ($e < $this->n && !$this->is($e, ';')) {
                if ($this->is($e, '{')) {
                    if (!$fn && !in_array($prev, [T_DOUBLE_COLON, T_OBJECT_OPERATOR, T_NULLSAFE_OBJECT_OPERATOR, '$'], true)) { break; }
                    $fn = false;
                }
                if ($this->is($e, T_FUNCTION)) { $fn = true; }
                if (isset($this->m[$e]) && $this->m[$e] > $e) { $e = $this->m[$e]; }
                $prev = $this->id[$e];
                $e = $this->nx($e + 1);
            }
            if ($this->is($e, '{')) {
                // property hooks
                array_push($p, ...$this->expr($s, $e));
                $he = $this->m[$e];
                array_push($p, $e, ...$this->hooks($e + 1, $he)); $p[] = $he;
                $k = $he + 1;
                continue;
            }
            array_push($p, ...$this->expr($s, $e + 1));
            $k = $e + 1;
        }
    }

    /** Property hook list between `{` and `}`: [attrs] [mods] [&] name
     *  [(params)] then `;` | `{ statements }` | `=> expr ;`. */
    private function hooks(int $k, int $end): array
    {
        $p = [];
        while (true) {
            $s = $this->nx($k);
            array_push($p, ...$this->raw($k, $s));
            if ($s >= $end) { return $p; }
            $j = $s;
            while ($j < $end && !$this->is($j, ';') && !$this->is($j, '{') && !$this->is($j, T_DOUBLE_ARROW)) {
                if (isset($this->m[$j]) && $this->m[$j] > $j) { $j = $this->m[$j]; }
                $j = $this->nx($j + 1);
            }
            array_push($p, ...$this->expr($s, $j));
            if ($this->is($j, '{')) {
                [$e, $q] = $this->stmtList($j + 1, []);
                $this->expect($e, '}');
                array_push($p, $j, ...$q); $p[] = $e;
                $k = $e + 1;
            } elseif ($this->is($j, T_DOUBLE_ARROW)) {
                $e = $this->stmtEnd($j);
                array_push($p, ...$this->expr($j, $e + 1));
                $k = $e + 1;
            } else {
                $p[] = $j;
                $k = $j + 1;
            }
        }
    }

    // ---------------------------------------------------------- expressions

    /**
     * Tokens [$a, $b) of an expression region, in order, with the
     * expression-level constructs inside rewritten: closures, match,
     * anonymous classes (and, in parameter lists, property hooks).
     */
    private function expr(int $a, int $b, bool $params = false): array
    {
        $p = [];
        $k = $a;
        $prev = null;     // previous meaningful token (`::{expr}` is not a hook list)
        while ($k < $b) {
            $t = $this->id[$k];
            $pv = $prev;
            if (!$this->trivia($k)) { $prev = $t; }
            if ($t === T_FUNCTION) {
                $f = $this->nx($k + 1);
                if ($this->is($f, '&') || $this->is($f, T_AMPERSAND_FOLLOWED_BY_VAR_OR_VARARG)
                        || $this->is($f, T_AMPERSAND_NOT_FOLLOWED_BY_VAR_OR_VARARG)) { $f = $this->nx($f + 1); }
                if ($this->is($f, '(')) {
                    [$e, $q] = $this->closure($k, $k);
                    array_push($p, ...$q);
                    $k = $e;
                    continue;
                }
            } elseif ($t === T_MATCH && $this->is($this->nx($k + 1), '(')) {
                [$k, $q] = $this->matchExpr($k);
                array_push($p, ...$q);
                continue;
            } elseif ($t === T_CLASS && $this->anonClassAt($k)) {
                [$k, $q] = $this->anonClass($k);
                array_push($p, ...$q);
                continue;
            } elseif ($params && $t === '{' && !in_array($pv, [T_DOUBLE_COLON, T_OBJECT_OPERATOR, T_NULLSAFE_OBJECT_OPERATOR, '$'], true)) {
                // promoted constructor property with hooks
                $e = $this->m[$k];
                array_push($p, $k, ...$this->hooks($k + 1, $e)); $p[] = $e;
                $k = $e + 1;
                continue;
            }
            $p[] = $k;
            $k++;
        }
        return $p;
    }

    private function matchExpr(int $s): array
    {
        $cond = $this->parenComp('C', $this->nx($s + 1));
        $o = $this->nx($cond[2]);
        $this->expect($o, '{');
        $e = $this->m[$o];
        $arms = ['L', $o, $e + 1, array_merge([$o], $this->expr($o + 1, $e), [$e])];
        return $this->construct('match', $s, [$this->tokComp('K', $s), $cond, $arms]);
    }

    /** `new [modifiers] class` (anonymous class) at the `class` token? */
    private function anonClassAt(int $k): bool
    {
        for ($j = $k - 1; $j >= 0; $j--) {
            if ($this->trivia($j)) { continue; }
            $t = $this->id[$j];
            if ($t === T_READONLY || $t === T_ATTRIBUTE || $t === ']') {
                if ($t === ']' && isset($this->m[$j]) && $this->id[$this->m[$j]] === T_ATTRIBUTE) { $j = $this->m[$j]; }
                continue;
            }
            return $t === T_NEW;
        }
        return false;
    }

    /** Anonymous class at `class`: [(args)] then the class tail. */
    private function anonClass(int $c): array
    {
        $k = $this->nx($c + 1);
        $prefix = [$c];
        $prefixEnd = $c + 1;
        if ($this->is($k, '(')) {
            $e = $this->m[$k];
            $prefix = array_merge($this->raw($c, $k), [$k], $this->expr($k + 1, $e), [$e]);
            $prefixEnd = $e + 1;
            $k = $this->nx($e + 1);
        }
        // anonymous classes keep the vanilla order (see the scrambler)
        return $this->classTail($prefix, $prefixEnd, $k, true);
    }
}
