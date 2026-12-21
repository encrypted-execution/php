# engine: the shared scrambling pipeline

The parts every image in this repository (`<version>/bookworm/apache/`) is
built from. Given a PHP source tree, it compiles a **private scrambled PHP
dialect** into the interpreter (CLI + Apache module); application code is
deep-copied and transformed into that dialect at container start and executed
by an interpreter that only understands it. Injected vanilla PHP does not
parse. See the top-level README for using the images.

This is a moving-target / code-diversity defense (the language-layer
instantiation of the Encrypted Execution thesis), not a confidentiality
boundary.

## Layout
- `scrambler/`   — Rust tool: picks the dialect, patches the Zend scanner (and `zend_API.c`, below), emits `token-map.json`. `--strict` (used by the images) fails on any patch site it cannot find, so a PHP version whose sources moved never yields a partial dialect.
- `transformer/` — PHP tool: rewrites application source into the dialect using PHP's own tokenizer (run by the vanilla CLI).
- `scripts/ee-build-dialect.sh` — resets the patched sources, runs the scrambler, regenerates the scanner, recompiles only the scanner, `zend_API` and tokenizer objects (in parallel; `--scanner-opt O1` for the per-container rebuild) and relinks only the CLI and `libphp.so`, installs `php.scrambled` + `libphp.so.scrambled` + the token map (refuses to install an interpreter that still accepts vanilla PHP). Used at image build time (baked dialect) and by the entrypoint at each container's first start (per-container dialect).
- `scripts/docker-ee-entrypoint.sh` — the images' entrypoint: builds the container's own dialect on first start (default; `SCRAMBLE_DIALECT=baked` skips it), swaps in the scrambled interpreter, self-checks it (fail closed), transforms `/usr/local/lib/php` (PEAR/pecl) and a deep copy of the app, points Apache at the copy.
- `tests/`       — image tests: `apache-test.sh` (Apache/HTTP/PEAR suite), `per-container-test.sh` (two containers, two dialects, cross-dialect rejection), `dropin-test.sh` (HTTP vanilla-vs-scrambled + injection), `validate.sh` (toy programs).
- `difftest/`    — differential tests against vanilla PHP (below).
- `toy/`         — validation programs and demo apps.

## Scrambling factors
`--factors keywords,operators,symbols,syntax` (or `all`).

| Factor | What it renames | Status |
|---|---|---|
| keywords  | `if`, `function`, `echo`, `die`/`exit`, `yield`, ... (69), plus PHP 8.4+ `public(set)` `protected(set)` `private(set)` | ✅ working |
| operators | `->`, `===`, `=>`, `&&`, `++`, `<<`, ... (34), plus the PHP 8.5 pipe `\|>` | ✅ working |
| symbols   | `{ } ( ) ; , @ ~ ! % \| ^ = + - *` (16, incl. curly braces) | ✅ working |
| syntax    | close tag `?>` | ✅ working |

**Intentionally left literal** (recognised by the Zend scanner/compiler via
hard-coded C or literal-string checks, so a grammar edit alone cannot move
them): the open tag `<?php`, type casts `(int)`/`(array)`/… , and every token
of a *simple* string interpolation (`"$o->p"`, `"$a[-1]"`, `"$a[key]"`,
`"$o?->p"`, in strings, heredocs and backticks). A `//`/`#` comment that ends
at a close tag is rewritten as an equivalent `/* */` comment (line numbers
preserved). Keywords used as names (`function list()`, `Foo::new()`,
`Foo::class`, `f(array: 1)`) are emitted literally: the transformer tokenizes
with `TOKEN_PARSE`, so the vanilla parser decides what is a keyword.

The scrambler also patches the places where the scanner or engine embeds a
renamed lexeme in *context*: the `enum` vs class-named-`Enum` lookahead, the
`&...$args` lookahead, `"${name}"`, the `{TOKENS}` class used by the string
var-offset state, the close tag's line counting, and internal-function default
values, which the engine compiles from source strings at runtime
(`htmlspecialchars($s, double_encode: false)`).
See `docs/symbol-scrambling.md` for why the previous "symbol scrambling is
impossible" conclusion was a methodology artifact, not a language limit.

## Validated on real software
Beyond the toys, the exact same scrambler + transformer run a **full scrambled
WordPress 6.7** (keywords + operators + symbols + close tag, mysqli/Apache
mod_php) — install, front page, admin, and REST API all serve correctly under
the private dialect. See the [`scrambled/`](https://github.com/encrypted-execution/wordpress/tree/main/scrambled) dir of the `encrypted-execution/wordpress` repo for that drop-in image and
its `test.sh`. The real codebase is what surfaced the literal-form edge cases
listed above.

## Differential testing (`difftest/`)
Vanilla PHP is the oracle: a program run under vanilla PHP and the same program
transformed and run under the scrambled PHP, at the same path, must give
identical stdout, stderr and exit code; compiled-only, the opcache opcode
dumps must be identical. Both interpreters ship in every image (`php.vanilla`
is the upstream build; with scrambling on, `php` is the scrambled one).

* `cases.sh`: regression corpus `difftest/cases/`, minimized repros of every
  bug found (`bugNN_*.php`) plus torture tests, each with its expected vanilla
  output (`NAME.expect`, or `NAME.expect-<major.minor>` where that PHP
  version's vanilla output differs, e.g. new deprecations). A case marked
  `@requires-php X.Y` is skipped on older versions. Every PR (toy-validation job).
* `zend-diff.sh`: PHP's own language tests (`Zend/tests`, `tests/lang`,
  `ext/tokenizer/tests`, from the image's own php-src) at runtime and at the
  opcode level. Every mismatch must be a by-design divergence listed in
  `zend-known-divergences-<major.minor>.txt` (8.3: 147, 8.5: 157 entries, each
  reviewed and categorized). Tests whose own output is nondeterministic with
  low entropy (small random ranges, stack-depth limits) are listed in
  `zend-nondeterministic.txt` and excluded from the runtime comparison only, on
  top of the automatic flaky detection. Every PR (toy-validation job).
* `corpus-diff.sh`: lint + opcode differential over any PHP tree
  (`-v SRC:/corpus`).

```bash
# from the repository root
docker build -f 8.5/bookworm/apache/Dockerfile -t ee-php:8.5-apache .
docker run --rm -v "$PWD/engine/difftest:/difftest:ro" ee-php:8.5-apache /difftest/cases.sh
# RESULT: 34 passed, 0 failed (dialect regression corpus, PHP 8.5)
mkdir -p /tmp/z && docker run --rm -v "$PWD/engine/difftest:/difftest:ro" -v /tmp/z:/results ee-php:8.5-apache /difftest/zend-diff.sh
# RESULT: PHP language-test differential clean
```

The same suites (plus WordPress/plugin and WordPress-PHPUnit differentials)
run in `encrypted-execution/wordpress` (`scrambled/difftest/`), where they were
developed; the scrambler, transformer and corpus are shared.

## Limitations (by design)
The dialect applies to source transformed before it runs. Anything that
produces or inspects PHP source at runtime sees the difference:
* `eval()` of vanilla strings is a ParseError (this is the injection
  defense). The engine's own runtime compilation (internal default values) is
  translated by the patched interpreter.
* PHP files written or downloaded at runtime (installed/updated plugins,
  `var_export` caches, generated templates, stream-wrapper sources) are vanilla
  until transformed.
* Code that tokenizes or reads PHP source: `token_get_all()`/`PhpToken`,
  `highlight_file()`/`php_strip_whitespace()`, regexes over its own source.
  `__COMPILER_HALT_OFFSET__` is correct for the transformed file, but its value
  differs.
* `short_open_tag` and `zend.multibyte` must be the same when transforming and
  when serving.
* PHPUnit mock objects and process isolation (generated code) do not work.
* Memory accounting differs slightly (larger source).
