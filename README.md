[![PR Validation](https://github.com/encrypted-execution/php/actions/workflows/pr-validation.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/pr-validation.yml)
[![Dialect validation](https://github.com/encrypted-execution/php/actions/workflows/engine-validation.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/engine-validation.yml)
[![Publish php images](https://github.com/encrypted-execution/php/actions/workflows/php-publish.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/php-publish.yml)

# Encrypted Execution PHP

A fork of the official [Docker `php` image](https://github.com/docker-library/php)
that shows how [Encrypted Execution](https://encrypted-execution.com) applies to
PHP: a drop-in `php:<version>-apache` image whose interpreter only understands a
**private dialect of PHP**. Keywords (72), operators (35), symbols (16, including
`{ } ( ) ; ,`) and the close tag are all renamed, and **every container generates
its own dialect** when it first starts. On start, the container
deep-copies your app, rewrites every `.php` file into that dialect, and serves
the copy with Apache. Your code needs no changes, and your mounted files are
never modified. **Vanilla PHP that an attacker drops onto the server does not
parse, so it does not run.**

Image names and tags follow upstream: `ghcr.io/encrypted-execution/php:8.5-apache`
is the counterpart of `php:8.5-apache`.

# Quick Start

Scrambling is **on by default**. Mount your app at `/var/www/html`, as with the
official image:

```bash
mkdir -p my-app
cat > my-app/index.php <<'PHP'
<?php
function greet(string $who): string { return "Hello, {$who}!"; }
echo greet("world"), " (PHP ", PHP_VERSION, ")\n";
PHP

docker run -d --name ee-demo -p 8080:80 \
  -v "$PWD/my-app:/var/www/html:ro" \
  ghcr.io/encrypted-execution/php:8.5-apache

until curl -fsS http://localhost:8080/; do sleep 1; done
# Hello, world! (PHP 8.5.14)
```

The first start takes a few seconds longer than upstream: the container
generates its own dialect and compiles it into the interpreter (about 5-10 s,
see below). Images are published for `linux/amd64` and `linux/arm64`.

## See the defense work

```bash
# 1. What the interpreter actually runs: your app, rewritten into the dialect
docker exec ee-demo cat /var/www/scrambled/index.php

# 2. Simulate an attacker dropping a vanilla PHP file into the served docroot
printf '%s\n' '<?php echo "pw" . "ned";' |
  docker exec -i ee-demo sh -c 'cat > /var/www/scrambled/evil.php'

curl -s http://localhost:8080/evil.php
# <b>Parse error</b>:  syntax error, unexpected double-quoted string &quot;pw&quot; ...
# rejected by the parser: "pwned" is never printed

docker logs ee-demo 2>&1 | grep 'PHP Parse error'
# [php:error] [pid 42] [client 172.17.0.1:51234] PHP Parse error:  syntax error, ... in /var/www/scrambled/evil.php on line 1
# the blocked attempt is in the container log (detection signal)

curl -s http://localhost:8080/
# Hello, world! (PHP 8.5.14)          <- your app keeps working

# 3. The CLI speaks the dialect too
docker exec ee-demo php -r 'echo "hi";'
# Parse error: syntax error, unexpected double-quoted string "hi" ...

docker rm -f ee-demo
```

## Why PHP: a reference implementation

PHP is the demonstration vehicle, not the end goal. The Zend engine is close to
a textbook lex/yacc interpreter: an re2c scanner
(`Zend/zend_language_scanner.l`) feeds a bison grammar
(`Zend/zend_language_parser.y`). That makes it the cleanest place to show every
layer of the technique in one working system, and this repository is intended
as a reference implementation of all of them:

* **Lexical:** keywords, operators, symbols and the close tag renamed in the
  scanner (on by default).
* **Grammar/syntax:** changing the grammar itself, such as statement order
  (opt-in, [`SCRAMBLE_GRAMMAR`](#grammar-scrambling-opt-in-scramble_grammar)).
* **Entry points:** secret open tags, with vanilla `<?php` trapped and logged
  as a honey trap (opt-in, [`SCRAMBLE_OPEN_TAG`](#secret-open-tags-opt-in-scramble_open_tag)).
* **Per-instance dialects:** every container generates its own dialect.
* **Transformation of trusted code:** the app is rewritten into the dialect at
  start-up; code that did not go through the transformer does not parse.

The same ideas apply below the language. A scanner's vocabulary plays the role
of a processor's instruction encodings (ISA) or of an ABI's calling convention
and syscall numbers: change it per build and code written for the canonical
form fails to bind. [encrypted-linux](https://github.com/encrypted-execution/encrypted-linux)
does this for the ABI and toolchain (seed-derived syscall numbers,
argument-register permutation, a per-build ELF OSABI gate), and
[evasive-linux](https://github.com/encrypted-execution/evasive-linux) for
kernel code layout at runtime (continuous re-randomisation via livepatch, with
a honey trap on stale addresses).

**Future work:** JavaScript in a Chrome fork, where every website or JavaScript
container gets its own scrambled dialect, so script that was not transformed
for that site does not parse. The target deployments are systems where the
operator controls all the code: digital sovereignty and embassy systems, and
closed-loop systems such as point-of-sale terminals, banks, airline reservation
systems and ATMs. Nothing for this exists in this repository yet.

The approach is described in the [Encrypted Execution](https://encrypted-execution.com)
thesis (Gore 2025). The patent underlying this work, USPTO 10,733,303
(Polymorphic Code Translation Systems and Methods, Gore et al.), is pledged to
the public domain by the author.

## Supported tags

| Tags | PHP | Variant | Dockerfile |
|---|---|---|---|
| `8.5.14-apache-trixie`, `8.5-apache-trixie`, `8.5.14-apache`, `8.5-apache`, `8.5`\*, `latest`\* | 8.5 | Apache (mod_php), Debian trixie | [`8.5/trixie/apache/Dockerfile`](8.5/trixie/apache/Dockerfile) |
| `8.5.14-apache-bookworm`, `8.5-apache-bookworm` | 8.5 | Apache (mod_php), Debian bookworm | [`8.5/bookworm/apache/Dockerfile`](8.5/bookworm/apache/Dockerfile) |

\* **Differs from upstream:** upstream's `php:8.5` and `php:latest` are its CLI
image (and `latest` is the newest minor, 8.6). This repository builds only the
Apache variant, so here `8.5` and `latest` point at `8.5-apache` (trixie).

The apache tags are exactly upstream's (`library/php` in
docker-library/official-images): `php:8.5-apache` is Debian trixie, and
bookworm only has `-bookworm` tags. The full-version tags (`8.5.14-...`) follow the
upstream release the image was built from. Every publish also pushes
revision-qualified `<git-sha>-8.5-apache-<suite>` tags, `<git-sha>-8.5-apache`
and `<git-sha>` (trixie). The dialect baked into each published image is random per publish,
but by default no container uses it (next section).

## A new dialect for every container

By default (`SCRAMBLE_DIALECT=per-container`) every container picks a fresh
random dialect on its first start and rebuilds the scrambled CLI and Apache
module for it, incrementally, from the PHP build tree kept in the image. So
pulling the public image does not reveal the dialect your container runs, and
code written for one container is rejected by every other one:

```bash
docker run -d --name ee-a -p 8081:80 ghcr.io/encrypted-execution/php:8.5-apache
docker run -d --name ee-b -p 8082:80 ghcr.io/encrypted-execution/php:8.5-apache
until curl -s -o /dev/null http://localhost:8081/ && curl -s -o /dev/null http://localhost:8082/; do sleep 1; done
docker logs ee-a 2>&1 | grep -E 'built in|fingerprint'
# [encrypted-execution] per-container dialect built in 5.3s
# [encrypted-execution] dialect fingerprint: f454dbf0cbc785a9
docker logs ee-b 2>&1 | grep fingerprint
# [encrypted-execution] dialect fingerprint: 78b5716134cb6b5f   <- a different dialect

# a payload written in A's dialect runs in A and is rejected by B
printf '%s\n' '<?php echo "pw" . "ned";' | docker exec -i ee-a sh -c 'cat > /tmp/p.php &&
  php.vanilla /usr/local/bin/ee-transform.php /tmp/p.php /tmp/a.php /var/lib/encrypted-execution/token-map.json >/dev/null &&
  cp /tmp/a.php /var/www/scrambled/a.php && cat /tmp/a.php' > a.php
curl -s http://localhost:8081/a.php        # pwned
docker exec -i ee-b sh -c 'cat > /var/www/scrambled/a.php' < a.php
curl -s http://localhost:8082/a.php        # <b>Parse error</b>: ...
docker rm -f ee-a ee-b; rm -f a.php
```

* **Time:** the rebuild (scrambler, re2c, recompiling 3 objects, relinking
  the CLI and `libphp.so`) took ~5 s with 4 CPUs and ~10 s with 1 CPU on arm64.
  It runs once per container: `docker restart` keeps the container's dialect and
  starts in ~2 s. A new container gets a new dialect.
* **Memory:** the rebuild needs about 384 MB; with less, the compiler is
  OOM-killed and the container stops (fail closed).
* **Fail closed:** if the rebuild fails for any reason the container exits; it
  never falls back to the baked or the vanilla interpreter.
* **PEAR / pecl:** `/usr/local/lib/php` is transformed into each container's
  own dialect at start (from a pristine copy taken at the container's first
  start), so `pear` and `pecl` keep working in every container.
* **Replicas:** containers that should accept the same code (e.g. behind a load
  balancer sharing a volume of generated files) can set the same
  `SCRAMBLE_SEED=<secret>`: they build the same dialect.
* **Fast start:** `SCRAMBLE_DIALECT=baked` skips the rebuild and uses the
  dialect baked into the image (shared by every container of that image; build
  your own image to keep it private, below). Useful for short-lived CLI runs
  such as `docker run --rm ... php script.php`.

## Use it like the official image

Derived images work as with upstream: at rest the image contains the vanilla
upstream `php` and `libphp.so`, so `docker-php-ext-install`, `pecl install`,
`composer install` and `php -r` in `RUN` steps behave exactly as they do on
`php:8.5-apache`. The scrambled interpreter is swapped in by the entrypoint when
the container starts.

```dockerfile
FROM ghcr.io/encrypted-execution/php:8.5-apache
RUN docker-php-ext-install mysqli pdo_mysql
# upstream's documented way to change the document root works unchanged
ENV APACHE_DOCUMENT_ROOT=/var/www/html/public
RUN sed -ri -e 's!/var/www/html!${APACHE_DOCUMENT_ROOT}!g' /etc/apache2/sites-available/*.conf
COPY . /var/www/html/
```

What the entrypoint does on every start (scrambling on):

0. on the container's first start, generates its dialect and rebuilds the
   interpreter (previous section);
1. installs the scrambled CLI and Apache module, then checks that the live
   interpreter rejects vanilla PHP and runs code in its dialect; if not, the
   container exits instead of serving (fail closed);
2. transforms PHP's own library tree (`/usr/local/lib/php`: PEAR, pecl) into
   the dialect, so `pear` and `pecl` keep working;
3. deep-copies `/var/www/html` (it can be mounted read-only) to
   `/var/www/scrambled` and transforms every `.php` file in the copy, except
   the paths in `EE_APP_EXCLUDE` (below), then makes the copy read-only to
   the web server (below);
4. points Apache at the copy: `/var/www/html` in the Apache config becomes
   `/var/www/scrambled`, and an `APACHE_DOCUMENT_ROOT` under `/var/www/html` is
   remapped the same way (`/var/www/html/public` -> `/var/www/scrambled/public`).

Then it runs upstream's `docker-php-entrypoint` with your command
(`apache2-foreground` by default).

This is **source-level lexical binding, not cryptographic authorization or
provenance**. Whatever the operator places in `APP_ROOT` before startup is
trusted input and is transformed; the transformer does not decide who wrote it.
Keep the source volume and derived-image build inputs under deployment access
control. The runtime hardening below protects the generated served copy from
the web-server user.

## Data directories: `EE_APP_EXCLUDE`

The app is deep-copied on every start. Directories that hold data rather than
code (uploads, caches) should not be: list them, relative to `/var/www/html`,
separated by `:` or newlines, and the copy gets a symlink to the original
instead. Writes through the link land in the original (your volume), so they
survive restarts, and large data is not copied.

```bash
docker run -d -p 8080:80 \
  -v wp-code:/var/www/html \
  -e EE_APP_EXCLUDE=wp-content/uploads:wp-content/cache \
  ghcr.io/encrypted-execution/php:8.5-apache
```

Excluded paths are **never transformed**, so a `.php` file in them is vanilla
PHP and does not parse: an attacker who uploads `shell.php` there gets a
Parse error. Without the exclusion, a file uploaded into the app tree would be
copied and transformed (and so run) at the next container start; excluding
upload directories closes that. A missing directory is created in the mount
if it is writable; absolute paths and `..` stop the container.

## In-place transformation and `fs.protected_regular`

The transformer writes each existing file in the served copy through an
`r+` (`O_RDWR`, no `O_CREAT`) handle, rather than creating a replacement or
using PHP's create/truncate convenience API. This works even when the source
was owned by another uid in a world-writable sticky directory and the kernel's
`fs.protected_regular` rules would reject an `O_CREAT` open. The regression
test exercises that exact condition, including the php image's own
`/var/www/html`. The subsequent default hardening still changes the copied
served tree to `root:root` with the modes below; the source is never rewritten.

## The served copy is read-only to the web server: `EE_SERVED_WRITABLE`

The transformed copy is code, so after the transform `/var/www/scrambled` and
everything copied into it are owned by `root:root`, with directories `0755`
and files `0644` (`0755` for files that had an execute bit), and no
world-writable or sticky bits, whatever the source's ownership and modes. The
web server (`www-data`) cannot create, modify or delete anything there, so an
attacker who gets code execution or a file-write primitive through the app
cannot plant or change served files. The source in `/var/www/html` is not
touched.

Paths in `EE_APP_EXCLUDE` are links to the original and keep its ownership
and modes: that is how to give the app a writable directory (uploads,
caches). An app that writes elsewhere in its own tree at run time (a
self-updater, a generated config) should have that path excluded.

`EE_SERVED_WRITABLE=true` keeps the source's ownership and modes in the copy
instead, as before this hardening, and logs a warning. Writes there are lost
at the next start anyway (the copy is rebuilt), and ordinary PHP generated at
runtime remains untransformed vanilla rather than being made runnable by the
writable setting.

## Secret open tags (opt-in): `SCRAMBLE_OPEN_TAG`

Off by default. With `SCRAMBLE_OPEN_TAG=true` the dialect also renames the
open tags: `<?php` (and the short `<?`) and `<?=` become secret tags of the
container's dialect, for example `<?crsrgo937xq` and `<?mrjufw6xluq`. The
transformer rewrites them like every other lexeme: templates, `?>` newline
handling, files without a close tag and `<?php` inside strings and comments
behave exactly as before. A **vanilla** open tag is then never PHP in this
container, so a dropped or included file cannot reach the parser at all:

```bash
docker run -d --name ee-ot -p 8080:80 -e SCRAMBLE_OPEN_TAG=true ghcr.io/encrypted-execution/php:8.5-apache
printf '%s\n' '<?php echo "pw" . "ned";' | docker exec -i ee-ot sh -c 'cat > /var/www/scrambled/evil.php'
curl -s http://localhost:8080/evil.php
# <b>Parse error</b>:  encrypted-execution: vanilla PHP open tag "<?php" (this code is not in the dialect of this interpreter) ...
docker logs ee-ot 2>&1 | grep 'vanilla PHP open tag'
# [php:warn] ... encrypted-execution: vanilla PHP open tag "<?php" in /var/www/scrambled/evil.php on line 1 rejected ...
```

| Value | A vanilla `<?php` / `<?=` (and `<?` with `short_open_tag`) |
|---|---|
| `false` (default) | unchanged: the open tag is vanilla, the code after it is a Parse error |
| `true` | **trap**: a ParseError with the message above; nothing runs. One `encrypted-execution: vanilla PHP open tag ... rejected` line goes to the error log on every attempt, even if you turn `log_errors` off (the ParseError itself is logged too, like every blocked injection: below) |
| `inert` | served as plain HTML (the attacker sees their own source; nothing runs) and logged the same way (`... served as inline HTML`) |

What it adds, honestly: with all factors on, vanilla code after a vanilla
`<?php` already fails to parse, so this is not a new block for dropped files.
It adds (1) a log line that names the attack (a dropped web shell, a poisoned
log or upload reached through a file-inclusion bug, `include` of `data://`)
instead of a generic Parse error; (2) a gate in
front of *every* file that does not depend on which tokens the payload uses,
which matters for reduced `SCRAMBLE_FACTORS`; (3) one more secret, but it is
in the first bytes of every served file, so anyone who can read one served
file has it. It does nothing for code that never passes an open tag:
`eval()` strings (already rejected by the dialect), deserialization gadgets
and SQL injection (they run your own, transformed code).

Notes:

* The tag is per dialect: a container with `SCRAMBLE_OPEN_TAG=true` gets its
  own (per container, or baked with `--build-arg SCRAMBLE_OPEN_TAG=true`, which
  also makes `true` the containers' default). It is chosen at the dialect's
  first build: turning it on for a container that already has a dialect
  without one stops the container (fail closed); recreate the container.
* `short_open_tag` must be the same when transforming and serving (as
  before). With it on (the image default: no `php.ini`), any `<?` in a vanilla
  file is a vanilla short tag and is trapped, including another container's
  secret tag.
* Code that looks for the literal `<?php` in your served files sees the secret
  tag instead: regexes over PHP source, `token_get_all()` (its `T_OPEN_TAG`
  text is the secret tag), tools that build PHP from a template and strip a
  known `<?php` prefix. A comment on the open tag's line
  (`<?php /* Template Name: Wide */ ?>`) is moved to a line of its own, with
  a line directive that keeps every line number exact, so header readers such
  as WordPress' `get_file_data()` still find it. See the compatibility notes in
  [`engine/README.md`](engine/README.md).

## Grammar scrambling (opt-in): `SCRAMBLE_GRAMMAR`

Off by default. With `SCRAMBLE_GRAMMAR=true`, each dialect also gets its own
**statement structure**, not only its own spelling. The container's parser is
regenerated (bison) so that the components of `if`, loops, `switch`/`match`,
`try`/`catch`, functions, methods, closures, classes and `return` come in a
secret order:

```php
if ($x > 1) { f(); }      // vanilla
if { f(); } [$x > 1]      // one dialect (shown in vanilla spelling)
return $a + 1;            // vanilla
$a + 1 return;            // the same dialect
```

Your code is restructured at start-up together with the spelling, keeping
comments and line numbers (`__LINE__`, warnings and stack traces are
unchanged). Code in vanilla statement order is a syntax error even if it uses
the dialect's spelling. Two containers that share a `SCRAMBLE_SEED` but have
different `SCRAMBLE_GRAMMAR_SEED`s reject each other's code. It costs about
0.3 s more at a container's first start with 4 CPUs (2.5 s on one CPU),
plus about 1.5 s for WordPress' transform. Limits:

* the space is small: 49,152 grammars, 15.58 bits;
* parse errors are not shown to clients: with a scrambled grammar the
  entrypoint sets `display_errors = Off` (they are logged; a visible error's
  line number would let a visitor probe the grammar in about 17 requests).
  Only an explicitly recognized true `EE_DISPLAY_ERRORS` value shows them again
  for debugging; unrecognized values keep errors Off and log a warning. The messages also
  drop the expected-token list and name tokens by their dialect spelling;
* expression statements keep PHP's structure.

Details: [`engine/docs/grammar-scrambling.md`](engine/docs/grammar-scrambling.md).

## Blocked injections are logged

Upstream's image ships no `php.ini`, so `log_errors` is off and a Parse error
is only shown to the client. This image adds
`/usr/local/etc/php/conf.d/encrypted-execution-logging.ini` with
`log_errors = On` (nothing else): the Parse error that rejects injected
vanilla PHP is written to Apache's error log, which is the container's stderr,
so it is in `docker logs` with the client address (see "See the defense work"
above). The CLI logs to stderr as well (it still displays errors on stdout, as
upstream; the log line is an extra `PHP Parse error: ...` on stderr).
`display_errors` is unchanged. To turn logging off, set `log_errors = Off` in a
later conf.d file (e.g. `zz-logging.ini`) or in a `php.ini`.

## Build your own with a private seed

The published image ships a baked dialect that anyone can read; it is only
used with `SCRAMBLE_DIALECT=baked`. If you want the fast baked start AND a
dialect nobody else has, build your own image and keep it in a private
registry:

```bash
git clone https://github.com/encrypted-execution/php.git
cd php
docker build -f 8.5/trixie/apache/Dockerfile \
  --build-arg SCRAMBLE_SEED="$(openssl rand -hex 16)" \
  -t my-php:8.5-apache .
```

The build context is the repository root (the scrambler, transformer and tests
in [`engine/`](engine) are shared by every version directory). The first build
compiles PHP from source (a few minutes); that stage is cached, so later builds
with a new seed only regenerate the scanner and relink (seconds). Leaving
`SCRAMBLE_SEED` empty also gives a fresh random dialect. Rebuild and redeploy
with a new seed whenever you want to rotate the dialect.

The generated Dockerfiles pin `PHP_BASE` to the reviewed official
multi-architecture registry digest for their version/suite. To update it,
resolve and review the new upstream index digest, change its explicit mapping
in `apply-templates.sh`, regenerate, and validate. A deliberate one-off
`--build-arg PHP_BASE=<ref>` override is available for controlled upstream
testing. See [`CONTRIBUTING.md`](CONTRIBUTING.md#updating-the-pinned-official-php-base).
The generated files carry those same version/suite digest pins. GitHub Actions
dependencies in the build, validation and publication workflows are likewise
referenced by full commit SHA (with the release version kept as a review
comment), rather than by a mutable action tag.

Only the PHP 8.5 Apache variants in the table above are current supported
images. The Rust engine under `engine/` is their implementation; the separate
Go pipeline is retained solely as deprecated research and migration history
(see below).

## Options

| Setting | Default | Meaning |
|---|---|---|
| `SCRAMBLE_ON_START` | `true` | `false` serves `/var/www/html` with the **vanilla** interpreter and **no injection protection** (debugging only; the container logs a loud warning). Any value other than `false`/`0`/`no`/`off` keeps scrambling on. |
| `APP_ROOT` | `/var/www/html` | Source tree to deep-copy and transform |
| `SCRAMBLED_ROOT` | `/var/www/scrambled` | Where the transformed copy is served from |
| `SCRAMBLE_DIALECT` | `per-container` | `per-container`: fresh dialect built at the container's first start. `baked`: the image's dialect, no rebuild |
| `SCRAMBLE_SEED` | random | Seed for the per-container dialect (same seed, same dialect; keep it secret) |
| `SCRAMBLE_FACTORS` | `all` | Factors of the per-container dialect: `keywords,operators,symbols,syntax` or `all` |
| `EE_APP_EXCLUDE` | empty | Paths under `APP_ROOT` (`:` or newline separated) symlinked into the served copy instead of copied and transformed (data directories) |
| `EE_SERVED_WRITABLE` | `false` | `true` keeps the source's ownership and modes in the served copy instead of `root:root` `0755`/`0644` (logs a warning). Use `EE_APP_EXCLUDE` for writable directories instead |
| `--build-arg PHP_BASE` | version/suite's pinned official digest | Override the reviewed upstream base for a controlled update; regenerate the template mapping to change the default |
| `--build-arg SCRAMBLE_SEED` | random | Seed for the image's baked dialect (keep it private) |
| `--build-arg SCRAMBLE_FACTORS` | `all` | Factors of the baked dialect |
| `SCRAMBLE_OPEN_TAG` | `false` | Opt-in secret open tags (above): `true` traps a vanilla `<?php`/`<?=`, `inert` serves it as HTML; both log it |
| `--build-arg SCRAMBLE_OPEN_TAG` | `false` | The same for the baked dialect, and the default of `SCRAMBLE_OPEN_TAG` in the image |
| `SCRAMBLE_GRAMMAR` | `false` | Opt-in grammar scrambling (below): the dialect also has its own statement structure |
| `SCRAMBLE_GRAMMAR_SEED` | derived from `SCRAMBLE_SEED` | Seed for the grammar alone (same spelling, different grammar; keep it secret) |
| `EE_DISPLAY_ERRORS` | empty | With a scrambled grammar, `display_errors` is forced `Off` (errors are logged). Only an explicitly recognized true value keeps PHP's setting, for debugging only (logs a warning). Unknown values keep it Off and warn. No effect without a scrambled grammar |
| `--build-arg SCRAMBLE_GRAMMAR` | `false` | The same for the baked dialect, and the default of `SCRAMBLE_GRAMMAR` in the image |

## Dialect secrecy inside the container

The dialect is the secret, so the files that reveal it are root-only after the
entrypoint has run (it also repairs them if a derived image loosened them):

| Path | Mode |
|---|---|
| `/var/lib/encrypted-execution/` (token map) | `0700` dir, map `0600`, root |
| `/usr/local/src/encrypted-execution/php` (patched scanner, objects, unstripped binaries) | `0700` root |
| `/usr/lib/apache2/modules/libphp.so` and `libphp.so.scrambled` | `0600` root: Apache loads modules as root before it starts the `www-data` workers |
| `/usr/local/bin/php` and `php.scrambled` | `0711` root: **execute-only**. `www-data` can run the scrambled CLI (cron jobs, `su www-data -s /bin/sh -c 'php ...'`) but not read it, and a process whose binary its user cannot read is non-dumpable, so `/proc/<pid>/mem` is closed too |
| `/usr/local/bin/php.vanilla` | `0700` root: only root may read or execute the vanilla interpreter. The entrypoint and root-driven transformation use it before/after activation; unprivileged application processes cannot bypass the dialect through it |
| `/usr/local/lib/php.ee-pristine` (vanilla PEAR copy) | `0700` root |

`SCRAMBLE_SEED` is removed from the environment Apache and PHP inherit
(`getenv()`, `$_SERVER`, `phpinfo()`). It also reaches the first-start
`ee-build-dialect`/scrambler pipeline **only through the environment, never
through process arguments**: the secrecy test observes the real build in
`/proc` and checks every process command line. The log only shows a fingerprint
(the first 16 hex digits of the token map's SHA-256). The startup entrypoint
runs as root; environment-based delivery is not a claim that other root
processes cannot inspect startup state. At rest the
image keeps the vanilla `php` (`0755`), so `docker-php-ext-install`, `pecl` and
`composer` in derived-image `RUN` steps work as usual.
At rest the image keeps the snapshots with upstream-compatible derived-build
permissions; the entrypoint makes `php.vanilla` root-only at runtime.
`engine/tests/secrecy-test.sh` checks all of this as `www-data`, both from a
shell and from PHP running in an Apache worker, with a root execution control
for the transformer and a control showing that the check detects a readable
file. It also scans `/proc` during the real per-container build to prove the
seed never appears in any process command line.

What this does **not** hide: the served code itself. `www-data` has to read
`/var/www/scrambled` to run it, so an attacker who can read arbitrary files
*and* knows the original source (a public CMS, or `/var/www/html` read the
same way) can line the two up and recover most of the dialect. The
root-only permissions remove the direct read of the dialect and of the
interpreter; they do not make an app with a file-disclosure bug safe.

## Limitations

The dialect applies to source that was transformed before it runs. Anything
that produces PHP source at runtime is vanilla, so it is rejected:

* `eval()` of vanilla strings (this is the injection defense);
* PHP files written or downloaded at runtime: plugins installed from an admin
  panel, `var_export` caches, generated templates. Put them in `/var/www/html`
  at build time, or restart the container so they are transformed;
* `pear install` / `pecl install` / `docker-php-ext-*` inside a running,
  scrambled container (run them in a `RUN` step instead, so they are part of
  the pristine copy each container transforms);
* code that includes absolute paths under `/var/www/html` loads the vanilla
  files (use paths relative to `__DIR__`);
* code that tokenizes or highlights its own source (`token_get_all()`,
  `highlight_file()`), and `phar.phar`; `short_open_tag` and `zend.multibyte`
  must be the same when transforming and when serving.

The full list, the factor table, and how each of these was measured is in
[`engine/README.md`](engine/README.md).

## How it is tested

Every PR builds every image (trixie and bookworm) natively on amd64 and arm64
and runs:

* `engine/tests/apache-test.sh`: Apache/HTTP suite. Scrambling-off control
  (app works, injected PHP executes, PEAR works); scrambling on by default (app
  works, the scrambled `libphp.so` is the loaded module, `php -r` rejected,
  injected file rejected next to the working app, `pear`/`pecl` work, read-only
  mount untouched, all still true after `docker restart`); a derived image with
  `docker-php-ext-install` and `APACHE_DOCUMENT_ROOT`; a dialect/interpreter
  mismatch stops the container before Apache starts;
* `engine/tests/per-container-test.sh`: two containers of one image get
  different dialects (token maps, transformed app and PEAR) and both work; a
  payload transformed for one runs there and is rejected by the other, both
  ways; `docker restart` keeps the dialect; read-only mount untouched; same
  `SCRAMBLE_SEED`, same dialect; `baked` mode; a failing rebuild stops the
  container; prints the rebuild and start times;
* `engine/tests/secrecy-test.sh`: `www-data` (shell and Apache worker) cannot
  read the token map, the scrambled module/CLI, the build tree or the workers'
  `/proc`, nor read or execute `php.vanilla`; the seed is not in PHP's
  environment, logs or any process argv during the dialect build; root can run
  the transformer and `www-data` can still run the scrambled CLI; a loosened
  file is detected (control) and re-hardened on restart;
* `engine/tests/app-exclude-test.sh`: `EE_APP_EXCLUDE` paths are symlinks,
  never transformed, vanilla PHP in them does not run (control: without the
  exclusion it would), writes persist, unsafe entries stop the container;
* `engine/tests/app-owner-test.sh`: app files owned by another uid in
  world-writable sticky (1777) directories, the php image's `/var/www/html`
  among them, are transformed in place and served (owner and mode kept, with
  `EE_SERVED_WRITABLE=true`) when
  the kernel's `fs.protected_regular` refuses `O_CREAT` opens there (control);
* `engine/tests/served-readonly-test.sh`: the served copy is `root:root`,
  `0755`/`0644`, no world-writable or sticky bits; `www-data` cannot create,
  modify, delete, rename or chmod anything in it from PHP or a shell; the
  `EE_APP_EXCLUDE` path stays writable; control: with `EE_SERVED_WRITABLE=true`
  the same PHP writes succeed;
* `engine/tests/dropin-test.sh`: the same app scrambled vs not, byte-identical over HTTP;
* `engine/tests/logging-test.sh`: a dropped vanilla file is rejected and its
  Parse error is in `docker logs` (control: with `log_errors = Off` it is not);
  start-up logs no PHP errors; the CLI displays on stdout and logs on stderr;
* `engine/tests/open-tag-test.sh`: `SCRAMBLE_OPEN_TAG`: a template-heavy app
  byte-identical to unscrambled with `short_open_tag` on and off; a dropped
  `<?php`/`<?=` file and a poisoned file reached through an LFI bug trapped
  and logged (control: the LFI runs unscrambled); `inert`; another
  container's payload never runs; flag off unchanged; fail closed.
  `engine/tests/flag-off-identity-test.sh`: with the flag off, the scrambler
  and transformer output is byte-identical to the published image's for the
  same seed. The dialect suites below also run on an image built with
  `--build-arg SCRAMBLE_OPEN_TAG=true`;
* `engine/tests/validate.sh`: toy programs byte-identical, original source rejected;
* `engine/difftest/cases.sh`: dialect regression corpus;
* `engine/difftest/zend-diff.sh`: PHP's own language tests (`Zend/tests`,
  `tests/lang`, `ext/tokenizer/tests`) run vanilla vs scrambled, at runtime and
  at the opcode level; every difference must be a listed by-design divergence
  or pass an exact layer-specific dynamic-cause gate. The self-rewrite gate
  handles only the `Zend/tests/bug78406.php` runtime case: when a dialect
  lexeme contains `bug`,
  it independently repeats that test's filtered include of its own transformed
  source and requires the reconstructed stdout, stderr and exit status to
  match the original mismatch byte for byte. With grammar scrambling on, a
  separate filter accepts only cases that were already syntax errors under
  vanilla PHP, only when every differing line on both sides is a parse-error
  message and the exit-status comparison is unchanged. Every remaining
  unexpected mismatch fails. Listed divergences that no longer occur are
  reported in `stale.txt` for cleanup; they are not confused with unexpected
  mismatches.
  The corpus and language-test totals are run outputs, not fixed claims about
  every future php-src archive.

Publishing runs the same suites on the exact image before pushing it.

# Repository layout

| Path | What |
|---|---|
| `Dockerfile.template`, `apply-templates.sh` | The one Dockerfile, and the script that generates every variant from it |
| `<version>/<suite>/apache/Dockerfile` | Generated: one image per upstream version and suite, `FROM php:<version>-apache-<suite>` |
| `engine/` | Shared engine: Rust scrambler, PHP source transformer, entrypoint, difftest corpus, tests |
| `legacy/go-pipeline/` | The deprecated Go-scrambler image (below) |

# Deprecated images

> **SECURITY WARNING: the original Go-pipeline image
> `ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian` must not be
> relied upon for injection protection.** Its incomplete lexical coverage
> permits execution through short-echo tags and backticks; it logs its token
> dictionary, gives that dictionary broad permissions, and downloads old PHP
> source without integrity verification. Its automatic publication is retired:
> already-published images remain available for migration, but no mutable
> `latest` will be published from that pipeline. This warning is only about the
> named legacy image; **it does not apply to the current
> `ghcr.io/encrypted-execution/php` images documented above.**

## `ghcr.io/encrypted-execution/scrambled-php`

> **Deprecated:** use `ghcr.io/encrypted-execution/php:8.5-apache`.

The first drop-in image (PHP 8.3, PHP's built-in web server). For one
transition period its `:latest` tag points at the newest
`ghcr.io/encrypted-execution/php` Apache image, which keeps the same contract
(app at `/var/www/html`, port 80, `SCRAMBLE_ON_START`) and accepts the old
`serve` command. Images pushed before the switch stay available by their
`<git-sha>` tags. Please move to the `php` image name: the alias will be removed.

## `ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian`

> **Deprecated:** use `ghcr.io/encrypted-execution/php:8.5-apache`.

**SECURITY WARNING: do not use this image as an injection defense.** The
original Go-scrambler source is retained in
[`legacy/go-pipeline/`](legacy/go-pipeline), but automatic publication of the
image and its build tools has been retired. Existing registry images are not
deleted. Incomplete lexical coverage permits short-echo/backtick execution; the
dictionary is logged and broadly readable, and the legacy build downloads old
source without integrity verification. It must not be relied upon for injection
protection. None of these legacy findings describes the current
`ghcr.io/encrypted-execution/php` image.

For historical migration context only: the legacy image scrambles **off**
unless `SCRAMBLE_ON_START=true`, recompiles PHP at container start, and mounts
the app at `/vanilla-html`:

```bash
docker run --rm -e SCRAMBLE_ON_START=true \
  -v "$PWD/my-php-app:/vanilla-html" -p 8080:80 \
  ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

See [`legacy/go-pipeline/8.5/README.md`](legacy/go-pipeline/8.5/README.md).

# WordPress

The same scrambler and transformer run a full scrambled WordPress under Apache:
see [`encrypted-execution/wordpress`](https://github.com/encrypted-execution/wordpress).

# License

All modifications, patches, changes: when not automatically applicable under The PHP License for whatever reason, are granted under the Apache 2.0 License.

NOTE: Copyrights to all code is belong to Polyverse Corporation. This isn't a problem unless you want to relicense this.
