# Results

All runs are reproducible via `scripts/validate.sh <factors> <seed>` and
`scripts/dropin-test.sh <factors> <seed>` on PHP 8.3 (official
`php:8.3-cli-bookworm` base), arm64.

## Scrambling factors (Task 2)

Validated by byte-identical output of `toy/hello.php`, `toy/features.php`
(interfaces, abstract/final classes, string interpolation, array access,
`match`, closures, recursion, casts, bit-shifts), and `toy/tags.php` (inline
HTML + `<?php … ?>`), each compared against vanilla PHP; plus a negative control
asserting the original source is rejected by the scrambled interpreter.

| Factor    | Lexemes renamed | Prior belief | Result |
|-----------|-----------------|--------------|--------|
| keywords  | 69 (`if`, `function`, `echo`, `and`/`or`/`xor`, …) | worked | ✅ byte-identical |
| operators | 34 (`->`, `?->`, `::`, `===`, `!==`, `=>`, `&&`, `\|\|`, `++`, `<<`, `**`, …) | "extremely complex" | ✅ byte-identical |
| symbols   | 16 incl. **curly braces** `{ }`, parens `( )`, `; , @ ~ ! % \| ^ = + - *` | "fundamentally impossible" | ✅ byte-identical |
| syntax    | close tag `?>` | n/a | ✅ byte-identical |

Runs: `validate.sh all demo1`, `validate.sh all demo2` → **3/3 pass each**, two
independent dialects. Deferred, with documented reasons: brackets `[ ]`
(var-offset-in-string needs transformer context tracking) and the open tag
`<?php` (hard-coded C check in the inline-HTML fast path — needs a C patch, not
a grammar edit). See `docs/symbol-scrambling.md`.

### Literal-form edge cases the transformer handles
Some constructs are recognised by the Zend **scanner/compiler** via hard-coded C
or literal-string checks rather than a grammar rule the scrambler can rename.
Scrambling them naively breaks the scrambled interpreter; the transformer emits
the correct literal form instead. Each was caught by running real software:

| Construct | Why it must stay literal | Transformer behaviour |
|---|---|---|
| `(int)` / `(array)` / `(unset)` casts | scanner has dedicated cast rules matching the literal type word | cast token passed through verbatim |
| `::class` magic constant | compiler checks the literal member string `"class"`, not the token | `class` after `::` left literal (lexes as identifier, magic still fires) |
| `"$obj->prop"`, `"$a[-1]"`, `"$a[key]"`, `"$o?->p"` (simple interpolation, also heredoc/backticks) | string sub-lexer matches these with literal rules | every token left literal inside simple interpolation; scrambled inside `{$…}` |
| `// comment ?>` | one-line comment terminates at `?>` via hard-coded C | rewritten as `/* comment */` so the comment ends before the scrambled close tag without shifting line numbers |
| keywords used as names (`function list()`, `Foo::new()`, `f(array: 1)`) | the parser accepts semi-reserved words as identifiers and uses their text as the name | tokenized with `TOKEN_PARSE`; identifiers emitted literally |
| `yield` vs `yield from` | plain-vs-composite scanner rules | only the plain `yield` rule is renamed; `yield from` stays literal |
| `die` / `exit` (both `T_EXIT`) | one token type, two spellings | each spelling renamed by content |

### Evidence (seed demo1, `echo "Hello, World!\n";`)
```
vanilla:   <?php
           echo "Hello, World!\n";
scrambled: <?php
           yx14zg6ud "Hello, World!\n"@+~
output:    Hello, World!      (identical)
```
Interpolation `$this->log[] = "call #{$this->count} -> {$who}";` becomes
`$this:-log[] +=; "call #{$this:-count!;| -> {$who!;|"@+~` — the `->` *inside*
`{$…}` is scrambled (real token), the literal `-> ` in the surrounding string
text is preserved, braces close with the renamed lexeme. Output identical.

## Drop-in image (Task 1)

`docker/Dockerfile` builds `FROM php:8.3-cli` with the full vanilla build cached
and an incremental scrambled recompile on top. One image, no multi-repo base
chain. `scripts/dropin-test.sh all demo1`:

| Mode (`SCRAMBLE_ON_START`) | Served from | Interpreter | HTTP body |
|---|---|---|---|
| `false` | `/var/www/html` (direct) | vanilla | baseline |
| `true`  | `/var/www/scrambled` (deep copy, transformed in place) | scrambled | **byte-identical** |

- ✅ scrambled HTTP response byte-identical to unscrambled
- ✅ mounted source never mutated (deep-copy isolation)

## Full scrambled WordPress (real-world proof)

The same scrambler + transformer, repackaged over `php:8.3-apache` with
mysqli/pdo_mysql, run a complete WordPress 6.7 under the private dialect. From
the `encrypted-execution/wordpress` repo (`scrambled/`), `./test.sh` builds the image, boots it with
mariadb, installs WordPress over HTTP, and checks the site — **8/8 pass** with
`SCRAMBLE_FACTORS=all` across independent seeds (`wp-all1`, `wp-all2-xyz`):

- install completes under the dialect
- front page HTTP 200, correct `<title>`, no PHP errors
- `wp-login.php` / `wp-admin` 200, REST API (`?rest_route=/`) 200 JSON
- zero `PHP Fatal`/`Parse error` in container logs

1249 PHP files transformed per boot, 0 failures. WordPress is what exercised
every edge case in the table above.

## Architecture notes
- **Rust** owns dialect choice + Zend scanner patching + `token-map.json`
  (replaces the old Go scrambler). Zero external crates; deterministic from a
  seed.
- **PHP** owns source transformation, using PHP's own `token_get_all()` so
  tokenization matches the target interpreter exactly (a Rust reimplementation
  of PHP's tokenizer would reduce correctness).
- The transformer runs under a **vanilla** `php.vanilla` snapshot; only the
  scrambled interpreter executes already-transformed code.
