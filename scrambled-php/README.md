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
them): the open tag `<?php`, type casts `(int)`/`(array)`/… , the `::class`
magic constant, `->` inside *simple* string interpolation, and the `?>` that
terminates a `//`/`#` comment. The transformer knows about each of these and
emits the correct literal form so the scrambled interpreter still accepts them.
See `docs/symbol-scrambling.md` for why the previous "symbol scrambling is
impossible" conclusion was a methodology artifact, not a language limit.

## Validated on real software
Beyond the toys, the exact same scrambler + transformer run a **full scrambled
WordPress 6.7** (keywords + operators + symbols + close tag, mysqli/Apache
mod_php) — install, front page, admin, and REST API all serve correctly under
the private dialect. See the [`scrambled/`](https://github.com/encrypted-execution/wordpress/tree/main/scrambled) dir of the `encrypted-execution/wordpress` repo for that drop-in image and
its `test.sh`. The real codebase is what surfaced the literal-form edge cases
listed above.
