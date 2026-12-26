# Results

> **Research provenance, organized by measurement date.** This file preserves
> the original PHP 8.3 and early PHP 8.5 results; those numbers describe the
> images and source heads named in each section, not a rerun at current `main`.
> The maintained capability and security contract is in the top-level and engine
> READMEs, the pinned `8.5/{trixie,bookworm}/apache/Dockerfile` files, and the
> current workflows. Run outputs, rather than a historical count copied from
> this file, are authoritative for a new validation run.
>
> Since the early measurements below, the merged engine added opt-in secret
> open tags and grammar scrambling, per-layer logging and grammar-oracle
> suppression, environment-only startup seed delivery, strict root-only dialect
> permissions, in-place transformation for `fs.protected_regular`, and the
> root-owned served-tree defaults with narrowly scoped writable exceptions.
> `difftest/zend-diff.sh` also gained the exact `bug78406` self-rewrite
> reconstruction gate and explicit reporting of stale known-divergence entries.
> The retired Go pipeline's original findings remain below and under `legacy/`
> for provenance; its publication workflows and unsupported security claims are
> not current capabilities.

## Archived PHP 8.3 measurements

The sections up to "PHP 8.5 + Apache" record the PHP 8.3 results of the
first drop-in image (`php:8.3-cli-bookworm` base, built-in web server), whose
`docker/` and `scripts/` paths have since moved to the versioned Apache layout
and `engine/tests/`. The command names and repository paths in these archived
paragraphs are historical and are not links to current files.

All runs were then reproducible via `scripts/validate.sh <factors> <seed>` and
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
mysqli/pdo_mysql, ran a complete WordPress 6.7 under the private dialect. In
the `encrypted-execution/wordpress` repository's then-existing `scrambled/`
layout, `./test.sh` built the image, booted it with
mariadb, installed WordPress over HTTP, and checked the site — **8/8 pass** with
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

## Archived PHP 8.5 + Apache measurements (2026-12-21)

`FROM php:8.5-apache-bookworm` (PHP 8.5.14), all factors, scrambled mod_php +
CLI, arm64 (Docker Desktop, Apple silicon), 2026-12-21. Every number below is
from `engine/tests/*` and `engine/difftest/*` run on the same image.

| What | Result |
|---|---|
| dialect | 124 lexemes: keywords 72 (69 + `public(set)` `protected(set)` `private(set)`), operators 35 (34 + `\|>`), symbols 16, close tag 1 |
| scrambler `--strict` on 8.5 sources | every patch site found, incl. `zend_API.c` (internal default values) |
| `tests/apache-test.sh` | 36 passed, 0 failed |
| `tests/dropin-test.sh` | 8 passed, 0 failed |
| `tests/validate.sh` | 8 passed, 0 failed |
| `difftest/cases.sh` | 34 passed, 0 failed (33 existing + `php84_85_syntax`) |
| `internal_defaults_all` | all 776 internal-function default values identical to vanilla |
| `difftest/zend-diff.sh` | 5,633 cases; 157 listed by-design divergences, 0 unexpected |
| full PHP build (cached stage) | ~98 s |
| new dialect (scrambler + re2c + incremental make + install) | ~9 s |
| container start -> first HTTP 200 (demo app) | ~0.6 s |

Regenerating the known-divergence list for 8.5: 105 entries carried over
unchanged from 8.3, 43 were 8.3 entries whose test moved into a subdirectory
(same category, same cause), and 9 were new tests, all `eval()` of vanilla
strings. Categories: eval 95, tokenizer 36, halt-offset 9, zend.multibyte 4,
highlight-strip 3, memory-accounting 3, runtime-generated-file 3,
short_open_tag 2, stream-wrapper-source 2.

## Per-container dialect (PHP 8.5, `SCRAMBLE_DIALECT=per-container`)

Each container builds its own dialect at first start with
`ee-build-dialect --scanner-opt O1`. Measured on arm64 (Docker Desktop, Apple
silicon), 2026-12-21:

| Step | Time |
|---|---|
| scrambler + re2c | < 0.1 s |
| scanner object, `-O2` (PHP's flags) | 6.2 s |
| scanner object, `-O1` (per-container) | 2.7 s |
| `zend_API` + `tokenizer` objects (parallel with the scanner) | 2.6 s |
| link CLI + `libphp.so` | ~0.9 s |
| whole rebuild (`per-container dialect built in`) | 4.9-5.3 s (4+ CPUs), 5.4 s (2), 9.7 s (1) |
| container start -> first HTTP 200, first start | 5.5-6.0 s |
| `docker restart` -> first HTTP 200 (dialect reused) | 1.8-1.9 s |
| minimum memory for the rebuild | 384 MB works; 256 MB OOM-kills the compiler and the container stops (fail closed) |

`-O1` vs `-O2` for the scanner: `php_strip_whitespace()` (scanner-bound) over
27,195 transformed files / 10.8 MB took 0.19 s at -O1 vs 0.22-0.43 s at -O2 (3
runs each): no measurable lexing cost. Skipping the default `make` target also
saves ~1.9 s (it rebuilt `phar.phar` by running the new scrambled CLI on
vanilla build scripts, failing harmlessly).

`tests/per-container-test.sh`: 25 passed, 0 failed (two containers: 124/124
lexemes differ; each one's payload runs in it and is rejected by the other).
All other suites (apache-test 36, dropin 8, validate 8, cases 34, zend-diff
clean) pass with per-container as the default, i.e. on `-O1`-scanner builds.
