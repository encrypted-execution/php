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

curl -s http://localhost:8080/
# Hello, world! (PHP 8.5.14)          <- your app keeps working

# 3. The CLI speaks the dialect too
docker exec ee-demo php -r 'echo "hi";'
# Parse error: syntax error, unexpected double-quoted string "hi" ...

docker rm -f ee-demo
```

## Supported tags

| Tags | PHP | Variant | Dockerfile |
|---|---|---|---|
| `8.5.14-apache-bookworm`, `8.5.14-apache`, `8.5-apache-bookworm`, `8.5-apache`, `8.5`, `latest` | 8.5 | Apache (mod_php), Debian bookworm | [`8.5/bookworm/apache/Dockerfile`](8.5/bookworm/apache/Dockerfile) |

The full-version tags (`8.5.14-...`) follow the upstream `php:8.5-apache-bookworm`
release the image was built from. Every publish also pushes immutable
`<git-sha>-8.5-apache` tags (plus `-amd64` / `-arm64`) and `<git-sha>` for the
newest version. The dialect baked into each published image is random per
publish, but by default no container uses it (next section).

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
   `/var/www/scrambled` and transforms every `.php` file in the copy;
4. points Apache at the copy: `/var/www/html` in the Apache config becomes
   `/var/www/scrambled`, and an `APACHE_DOCUMENT_ROOT` under `/var/www/html` is
   remapped the same way (`/var/www/html/public` -> `/var/www/scrambled/public`).

Then it runs upstream's `docker-php-entrypoint` with your command
(`apache2-foreground` by default).

## Build your own with a private seed

The published image ships a baked dialect that anyone can read; it is only
used with `SCRAMBLE_DIALECT=baked`. If you want the fast baked start AND a
dialect nobody else has, build your own image and keep it in a private
registry:

```bash
git clone https://github.com/encrypted-execution/php.git
cd php
docker build -f 8.5/bookworm/apache/Dockerfile \
  --build-arg SCRAMBLE_SEED="$(openssl rand -hex 16)" \
  -t my-php:8.5-apache .
```

The build context is the repository root (the scrambler, transformer and tests
in [`engine/`](engine) are shared by every version directory). The first build
compiles PHP from source (a few minutes); that stage is cached, so later builds
with a new seed only regenerate the scanner and relink (seconds). Leaving
`SCRAMBLE_SEED` empty also gives a fresh random dialect. Rebuild and redeploy
with a new seed whenever you want to rotate the dialect.

## Options

| Setting | Default | Meaning |
|---|---|---|
| `SCRAMBLE_ON_START` | `true` | `false` serves `/var/www/html` with the **vanilla** interpreter and **no injection protection** (debugging only; the container logs a loud warning). Any value other than `false`/`0`/`no`/`off` keeps scrambling on. |
| `APP_ROOT` | `/var/www/html` | Source tree to deep-copy and transform |
| `SCRAMBLED_ROOT` | `/var/www/scrambled` | Where the transformed copy is served from |
| `SCRAMBLE_DIALECT` | `per-container` | `per-container`: fresh dialect built at the container's first start. `baked`: the image's dialect, no rebuild |
| `SCRAMBLE_SEED` | random | Seed for the per-container dialect (same seed, same dialect; keep it secret) |
| `SCRAMBLE_FACTORS` | `all` | Factors of the per-container dialect: `keywords,operators,symbols,syntax` or `all` |
| `--build-arg SCRAMBLE_SEED` | random | Seed for the image's baked dialect (keep it private) |
| `--build-arg SCRAMBLE_FACTORS` | `all` | Factors of the baked dialect |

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

Every PR builds every image natively on amd64 and arm64 and runs:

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
* `engine/tests/dropin-test.sh`: the same app scrambled vs not, byte-identical over HTTP;
* `engine/tests/validate.sh`: toy programs byte-identical, original source rejected;
* `engine/difftest/cases.sh`: dialect regression corpus;
* `engine/difftest/zend-diff.sh`: PHP's own language tests (`Zend/tests`,
  `tests/lang`, `ext/tokenizer/tests`; 5,633 cases on 8.5) run vanilla vs
  scrambled, at runtime and at the opcode level; every difference must be a
  listed by-design divergence.

Publishing runs the same suites on the exact image before pushing it.

# Repository layout

| Path | What |
|---|---|
| `<version>/bookworm/apache/Dockerfile` | One image per upstream version and variant, `FROM php:<version>-apache-bookworm` |
| `engine/` | Shared engine: Rust scrambler, PHP source transformer, entrypoint, difftest corpus, tests |
| `legacy/go-pipeline/` | The deprecated Go-scrambler image (below) |

# Deprecated images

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

The original Go-scrambler image, now built from
[`legacy/go-pipeline/`](legacy/go-pipeline). It is still published and tested
(the same suite as before) so existing users are not broken, but it gets no
dialect fixes. It scrambles only keywords and one symbol, and known bugs remain:
`Foo::class` fails, keyword-named members (`$x->class`, `$obj->list()`) break,
and `"$a[list]"` reads a different array key. It is also used differently:
scrambling is **off** unless `SCRAMBLE_ON_START=true`, PHP is recompiled at
container start, and the app is mounted at `/vanilla-html`:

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
