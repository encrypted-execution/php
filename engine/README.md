# engine: the shared scrambling pipeline

The parts every image in this repository (`<version>/<suite>/apache/`) is
built from. Given a PHP source tree, it compiles a **private scrambled PHP
dialect** into the interpreter (CLI + Apache module); application code is
deep-copied and transformed into that dialect at container start and executed
by an interpreter that only understands it. Injected vanilla PHP does not
parse. See the top-level README for using the images.

This is a moving-target / code-diversity defense (the language-layer
instantiation of the Encrypted Execution thesis), not a confidentiality
boundary.

**Why PHP.** Zend is a near-textbook lex/yacc interpreter (an re2c scanner,
`Zend/zend_language_scanner.l`, and a bison grammar,
`Zend/zend_language_parser.y`), so this engine serves as the reference
implementation for every layer of the technique: lexical renaming in the
scanner, grammar/syntax changes (opt-in, [below](#grammar-scrambling---grammar-scramble_grammar-opt-in)), entry-point traps (open
tags), per-instance dialects, and transformation of trusted code. The same
ideas apply to ISAs, ABIs and the kernel
([encrypted-linux](https://github.com/encrypted-execution/encrypted-linux),
[evasive-linux](https://github.com/encrypted-execution/evasive-linux)), and a
per-site JavaScript dialect in a Chrome fork is planned future work. See
[Why PHP: a reference implementation](../README.md#why-php-a-reference-implementation).

## Layout
- `scrambler/`   — Rust tool: picks the dialect, patches the Zend scanner (and `zend_API.c`, below), emits `token-map.json`. `--strict` (used by the images) fails on any patch site it cannot find, so a PHP version whose sources moved never yields a partial dialect.
- `transformer/` — PHP tool: rewrites application source into the dialect using PHP's own tokenizer (run by the vanilla CLI).
- `scripts/ee-build-dialect.sh` — resets the patched sources, runs the scrambler, regenerates the scanner, recompiles only the scanner, `zend_API` and tokenizer objects (in parallel; `--scanner-opt O1` for the per-container rebuild) and relinks only the CLI and `libphp.so`, installs `php.scrambled` + `libphp.so.scrambled` + the token map (refuses to install an interpreter that still accepts vanilla PHP). Used at image build time (baked dialect) and by the entrypoint at each container's first start (per-container dialect).
- `scripts/docker-ee-entrypoint.sh` — the images' entrypoint: builds the container's own dialect on first start (default; `SCRAMBLE_DIALECT=baked` skips it), swaps in the scrambled interpreter, self-checks it (fail closed), transforms `/usr/local/lib/php` (PEAR/pecl) and a deep copy of the app, points Apache at the copy. Excluded data paths are symlinks; the rest becomes `root:root` `0755`/`0644` (`0755` for executable files) unless `EE_SERVED_WRITABLE=true` explicitly keeps source modes. Dialect material is hardened, `php.vanilla` is root-only `0700`, and both seeds are unset before the requested command.
- `tests/`       — image tests: `apache-test.sh` (Apache/HTTP/PEAR suite), `per-container-test.sh` (two containers, two dialects, cross-dialect rejection), `dropin-test.sh` (HTTP vanilla-vs-scrambled + injection), `validate.sh` (toy programs), `grammar-test.sh` (grammar seeds, negative/control/cross-container), `grammar-conflicts-test.sh` (LALR(1) proof over every grammar), `flag-off-identity-test.sh` (opt-in flags off = published image).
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
| open tag (opt-in: `--open-tag`, `SCRAMBLE_OPEN_TAG`, not part of `all`) | `<?php` / short `<?` and `<?=`; vanilla open tags trapped or inert, and logged | ✅ working, off by default |
| grammar (opt-in: `--grammar`, `SCRAMBLE_GRAMMAR`, not part of `all`) | statement **structure**: the order (and bracketing) of the components of `if`/`elseif`, `while`, `do`, `for`, `foreach`, `switch`, `match`, `try`/`catch`, functions, methods, closures, classes and `return`; 49,152 grammars (15.58 bits) | ✅ working, off by default |

**Intentionally left literal** (recognised by the Zend scanner/compiler via
hard-coded C or literal-string checks, so a grammar edit alone cannot move
them): the open tag `<?php` (unless `--open-tag`: below), type casts `(int)`/`(array)`/… , and every token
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

### Open tags (`--open-tag trap|inert`, opt-in)
The open tag is not only a grammar rule: the INITIAL-state inline-HTML fast
path decides in C where HTML ends (`<?=`, `<?php` + blank, `<?` with
`short_open_tag`). The scrambler therefore replaces the four INITIAL rules
and patches that test: the dialect's tags `<?xxxxxxxxx` (open; consumes one
following blank or newline, like `<?php`, but does not need one, so a short
`<?echo` maps cleanly) and `<?yyyyyyyyy` (echo) open PHP, and the vanilla
spellings keep their vanilla match conditions but never open PHP: `trap`
throws a ParseError, `inert` lets them be inline HTML; both write one
`encrypted-execution: vanilla PHP open tag` line to the error log (PARSER mode
only: `token_get_all()`/`highlight_*()` of vanilla source just see inline
HTML). The engine's own runtime compile that starts at an open tag (internal
default values, `zend_API.c`) gets the dialect's tag. The draws come after
every other lexeme, so with the option off a seed gives exactly the dialect it
gave before.

Compatibility (measured, PHP 8.5 + WordPress 7.2):
* unchanged: mixed HTML/PHP templates, several blocks per file, `?>` eating
  its newline (headers), files ending without `?>` or with a bare `<?php`, BOM,
  `<?php` in strings/heredocs/comments, CLI shebang scripts, `php -l`/`-w`,
  opcache, `include`/`require` of transformed files, PEAR/pecl;
* `token_get_all()` of dialect source: `T_OPEN_TAG` text is the secret tag;
  with `TOKEN_PARSE` the dialect's echo tag is reported as `T_ECHO` (the
  tokenizer recognises `<?=` by its length); highlight/tokenize of vanilla
  source strings sees inline HTML (zend-diff: `open-tag-tokenizer`);
* vanilla PHP produced at runtime (generated includes, `auto_prepend_file`
  outside the app, phar stubs, `data://` includes) is trapped instead of
  failing later (`open-tag-runtime`). Phar archives built by vanilla PHP were
  already not runnable (their stub is vanilla);
* file headers on the open tag's line: WordPress `get_file_data()` reads
  `Plugin Name:` / `Template Name:` headers with a regex that allows a
  literal `<?php` before them (`/^(?:[ \t]*<\?php)?[ \t\/*#@]*Plugin Name:/`)
  but not a secret tag. So when a scrambled open tag is followed on its line
  by a comment (`<?php /* Template Name: Wide */ ?>`, `<?php // Plugin Name: X`),
  the transformer writes the tag, a newline, then the comment, and puts a
  `/*@line N*/` directive (the scanner rule grammar scrambling uses, added
  whenever the open tag or the grammar is scrambled) before the next token, so
  `__LINE__`, errors, reflection and opcode line numbers are unchanged
  (`toy/opentag-app/hdrline*.php`, checked byte-for-byte against vanilla and
  against WordPress' regex by `tests/open-tag-test.sh`). Without a secret
  open tag nothing changes;
* glue that builds PHP by prefixing `<?php` to a snippet and stripping it from
  the transformer output must strip the dialect's tag instead (the WordPress
  image's `WORDPRESS_CONFIG_EXTRA` translation does this and fails closed
  until it is adapted);
* `short_open_tag` must match between transforming and serving (as before).

### Grammar scrambling (`--grammar`, `SCRAMBLE_GRAMMAR`, opt-in)
The lexical factors rename tokens; the grammar keeps PHP's statement
structure. `--grammar` also rewrites `Zend/zend_language_parser.y`: for each
of 15 constructs the dialect puts the components in a seed-chosen order that
is never the vanilla one (`if {body} [cond]`, `(cond) while {body}`,
`$x return;`, `function f: int [int $a] {...}`, `class C {...} implements I
extends B`, ...). The bison actions are only renumbered, so the AST and the
opcodes are vanilla PHP's. `ee-build-dialect` regenerates the parser with
bison (installed in the image), fails on any conflict (`%expect 0`) or on any
precedence-resolved conflict vanilla does not have, keeps the vanilla token
header, and recompiles only the parser object. Every one of the 49,152
grammars was checked this way (`tests/grammar-conflicts-test.sh`, sharded in
CI).

The transformer restructures the code with a token-level rewriter on top of
the lexical pass. Comments, docblocks, heredocs, inline HTML and alternative
syntax are kept. It emits `/*@line N*/` comments, which the dialect's scanner
(one added rule) turns into line-number updates, so `__LINE__`, warnings,
exception lines and reflection start/end lines are identical. The choice is
recorded as `"@grammar.<construct>"` entries in the token map. With the flag
off, a seed gives byte-identical dialects and transformer output
(`tests/flag-off-identity-test.sh`). `SCRAMBLE_GRAMMAR_SEED` draws the grammar
alone (same spelling, different grammar). The build and the entrypoint both
check that code transformed lexically only (vanilla statement order) is
rejected.

Costs, limits and the layer-by-layer mapping to ISA encodings and ABI calling
conventions are in [`docs/grammar-scrambling.md`](docs/grammar-scrambling.md).
In short:

* +0.3 s per container on 4 CPUs (+2.5 s on one) for bison plus the parser
  object;
* WordPress core transforms in 2.7 s instead of 1.2 s;
* syntax errors drop bison's `expecting ...` list and name tokens by their
  dialect spelling. Their line numbers would still reveal the grammar to an
  adaptive attacker, so the entrypoint sets `display_errors = Off` when the
  grammar is scrambled; errors are logged (`EE_DISPLAY_ERRORS=on` to show
  them; an unrecognized non-empty value keeps them Off and warns;
  `tests/grammar-errors-test.sh`);
* expression statements are not restructured;
* source that does not parse in vanilla PHP is left in vanilla order.

zend-diff adds `difftest/zend-known-divergences-8.5-grammar.txt` (tests that
do not parse in vanilla PHP either), and `tests/grammar-test.sh` runs the
toys and the regression corpus over several grammar seeds, with negative,
control and cross-container checks.

## Validated on real software
Beyond the toys, the current downstream image runs **WordPress 7.2** with all
lexical factors, secret open tags and grammar scrambling enabled by default.
Its CI covers installation and authenticated/admin/REST responses, plugins and
themes, injection and cross-container controls, non-Apache startup and `docker
exec`, a nonempty core compile differential, and 40 grammar seeds (120 exact
grammar-on plus 120 exact grammar-off file checks). A three-way stock /
EE-off / EE-scrambled differential exercises six plugins over exactly 50 routes;
see [`encrypted-execution/wordpress`](https://github.com/encrypted-execution/wordpress#what-ci-proves)
and its `tests/` workflows. The earlier WordPress 6.7 measurements are retained
as dated research provenance in `RESULTS.md`, not presented as the current test
suite. Real WordPress use is what surfaced the literal-form edge cases above.

## Differential testing (`difftest/`)
Vanilla PHP is the oracle: a program run under vanilla PHP and the same program
transformed and run under the scrambled PHP, at the same path, must give
identical stdout, stderr and exit code; compiled-only, the opcache opcode
dumps must be identical. Both interpreters ship in every image (`php.vanilla`
is the upstream build; with scrambling on, `php` is the scrambled one). At
runtime the entrypoint makes `php.vanilla` root-only `0700`; these differential
and transformation tools run as root. Derived-image build steps still see the
upstream-compatible at-rest permissions before the entrypoint runs.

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
  A listed entry that stops diverging is exported to `stale.txt` as informational
  cleanup evidence. An unlisted difference fails unless an exact layer-specific
  gate accounts for it. For self-rewritten source the accepted case is only
  `Zend/tests/bug78406.php` at runtime: this test filters
  its own transformed source, and `self-rewrite-gate.sh` independently replays
  that filtered include in a fresh process and requires byte-identical stdout,
  stderr and exit status. The gate first requires the known vanilla result, a
  scrambled parse error, and an actual `bug` substring in a dialect replacement;
  it does not blanket-ignore self-rewriting tests or parser mismatches.
  Separately, grammar-on accepts only already-invalid vanilla syntax-error
  tests whose differences consist exclusively of parse-error lines on both
  sides and whose exit-status comparison is unchanged. Any remaining
  unexpected mismatch fails.
* `corpus-diff.sh`: lint + opcode differential over any PHP tree
  (`-v SRC:/corpus`).

```bash
# from the repository root
docker build -f 8.5/trixie/apache/Dockerfile -t ee-php:8.5-apache .
docker run --rm -v "$PWD/engine/difftest:/difftest:ro" ee-php:8.5-apache /difftest/cases.sh
# RESULT: 35 passed, 0 failed (dialect regression corpus, PHP 8.5)
mkdir -p /tmp/z && docker run --rm -v "$PWD/engine/difftest:/difftest:ro" -v /tmp/z:/results ee-php:8.5-apache /difftest/zend-diff.sh
# RESULT: PHP language-test differential clean
```

Related WordPress core, plugin and theme compile differentials, plus the
three-way live plugin differential, run in
[`encrypted-execution/wordpress/tests/difftest/`](https://github.com/encrypted-execution/wordpress/tree/main/tests/difftest),
where the differential approach was developed. The unused WordPress-PHPUnit
convenience path was removed; it is not part of the current proof surface.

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
