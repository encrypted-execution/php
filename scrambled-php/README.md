# scrambled-php

[![scrambled-php](https://github.com/encrypted-execution/php/actions/workflows/scrambled-php.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/scrambled-php.yml)

A drop-in replacement for the official `php` Docker image that compiles a
**per-build scrambled PHP dialect** into the interpreter. Application code
mounted at `/var/www/html` is deep-copied and transformed into the build's
private dialect, then executed by an interpreter that only understands that
dialect. Injected vanilla PHP will not parse. Scrambling is ON by default;
`SCRAMBLE_ON_START=false` serves the app as-is with vanilla PHP (no protection,
loud warning in the log).

Published (amd64 + arm64) as `ghcr.io/encrypted-execution/scrambled-php` by
`.github/workflows/scrambled-php-publish.yml`; see the top-level README Quick
Start. A published image ships its dialect, so build your own with a private
`SCRAMBLE_SEED` if you need one nobody else has.

This is a moving-target / code-diversity defense (the language-layer
instantiation of the Encrypted Execution thesis), not a confidentiality
boundary.

## Layout
- `scrambler/`   — Rust tool: picks the dialect, patches the Zend lexer, emits `token-map.json`.
- `transformer/` — PHP tool: rewrites application source into the dialect using PHP's own tokenizer.
- `docker/`      — drop-in image (`FROM php:8.3-cli`, full vanilla build cached, incremental scrambled recompile).
- `toy/`         — validation programs (hello world + a feature-stress program).
- `scripts/`     — `validate.sh`: proves scrambled output is byte-identical to vanilla, and that the original source is rejected by the dialect.

## Scrambling factors
`--factors keywords,operators,symbols,syntax` (or `all`).

| Factor | What it renames | Status |
|---|---|---|
| keywords  | `if`, `function`, `echo`, `die`/`exit`, `yield`, ... (69) | ✅ working |
| operators | `->`, `===`, `=>`, `&&`, `++`, `<<`, ... (34) | ✅ working |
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
dumps must be identical. Both interpreters ship in the `scrambled` image.

* `cases.sh`: regression corpus `difftest/cases/`, minimized repros of every
  bug found (`bugNN_*.php`) plus torture tests, each with its expected vanilla
  output. Every PR (toy-validation job).
* `zend-diff.sh`: PHP's own language tests (`Zend/tests`, `tests/lang`,
  `ext/tokenizer/tests`, from the image's own php-src) at runtime and at the
  opcode level. Every mismatch must be a by-design divergence listed in
  `zend-known-divergences.txt`. Every PR (toy-validation job).
* `corpus-diff.sh`: lint + opcode differential over any PHP tree
  (`-v SRC:/corpus`).

```bash
docker build -f docker/Dockerfile --target scrambled --build-arg SCRAMBLE_FACTORS=all -t sp .
docker run --rm -v "$PWD/difftest:/difftest:ro" sp /difftest/cases.sh      # RESULT: 33 passed, 0 failed
docker run --rm -v "$PWD/difftest:/difftest:ro" -v /tmp/z:/results sp /difftest/zend-diff.sh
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
