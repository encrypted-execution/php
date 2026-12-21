
[![Publish Encrypted Execution Tools](https://github.com/encrypted-execution/php/actions/workflows/build-tools-publish.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/build-tools-publish.yml)

[![Publish 8.5 Apache on Debian Bookworm](https://github.com/encrypted-execution/php/actions/workflows/8.5-apache-publish.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/8.5-apache-publish.yml)

[![scrambled-php](https://github.com/encrypted-execution/php/actions/workflows/scrambled-php.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/scrambled-php.yml)

[![Publish scrambled-php drop-in image](https://github.com/encrypted-execution/php/actions/workflows/scrambled-php-publish.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/scrambled-php-publish.yml)

# Encrypted Execution PHP

This is a fork of the Docker PHP demonstrating how [Encrypted Execution](https://encrypted-execution.com) can be applied to PHP, and consumed seamlessly by PHP users or even hosters.

# Quick Start

## Run your PHP app with a scrambled interpreter (recommended)

`ghcr.io/encrypted-execution/scrambled-php` is a drop-in PHP image whose
interpreter only understands a **private, per-build dialect of PHP**: keywords
(69), operators (34), symbols (16, including `{ } ( ) ; ,`) and the close tag
are all renamed. On start, the container deep-copies your app, rewrites every
`.php` file into that dialect, and serves the copy. Your code needs no changes,
and your mounted files are never modified. **Vanilla PHP that an attacker
manages to drop onto the server does not parse, so it does not run.**

Scrambling is **on by default**. Mount your app at `/var/www/html`, just like
the official `php` image:

```bash
mkdir -p my-app
cat > my-app/index.php <<'PHP'
<?php
function greet(string $who): string { return "Hello, {$who}!"; }
echo greet("world"), "\n";
PHP

docker run -d --name scrambled-demo -p 8080:80 \
  -v "$PWD/my-app:/var/www/html:ro" \
  ghcr.io/encrypted-execution/scrambled-php:latest

until curl -fsS http://localhost:8080/; do sleep 1; done
# Hello, world!
```

Images are published for `linux/amd64` and `linux/arm64` (PHP 8.3, served by
PHP's built-in web server on port 80).

### See the defense work

```bash
# 1. What the interpreter actually runs: your app, rewritten into the dialect
docker exec scrambled-demo cat /var/www/scrambled/index.php

# 2. Simulate an attacker dropping a vanilla PHP file into the served docroot
printf '%s\n' '<?php echo "pw" . "ned";' |
  docker exec -i scrambled-demo sh -c 'cat > /var/www/scrambled/evil.php'

curl -s http://localhost:8080/evil.php
# <b>Parse error</b>:  syntax error, unexpected double-quoted string &quot;pw&quot; ...
# rejected by the parser: "pwned" is never printed

curl -s http://localhost:8080/
# Hello, world!                        <- your app keeps working

docker rm -f scrambled-demo
```

### Build your own with a private seed

A published image necessarily ships its dialect: anyone can pull
`scrambled-php:latest` and read its token map, so it stops generic, automated
payloads but not an attacker who targets that public image specifically. For a
dialect nobody else has, build your own image from a random seed and keep it
in a private registry:

```bash
git clone https://github.com/encrypted-execution/php.git
cd php/scrambled-php
docker build -f docker/Dockerfile --target dropin \
  --build-arg SCRAMBLE_FACTORS=all \
  --build-arg SCRAMBLE_SEED="$(openssl rand -hex 16)" \
  -t my-scrambled-php .
```

The first build compiles PHP from source (several minutes); the vanilla build
is cached, so later builds with a new seed only recompile the lexer. Rebuild
(and redeploy) with a new seed whenever you want to rotate the dialect.

### Options

| Setting | Default | Meaning |
|---|---|---|
| `SCRAMBLE_ON_START` | `true` | Set to `false` to serve the mounted app with **vanilla** PHP and **no injection protection** (debugging only; the container logs a loud warning). Any value other than `false`/`0`/`no`/`off` keeps scrambling on. |
| `--build-arg SCRAMBLE_FACTORS` | `all` | `keywords,operators,symbols,syntax` or `all` |
| `--build-arg SCRAMBLE_SEED` | random | Seed for a reproducible dialect |

Details, the factor list, and test results: [`scrambled-php/README.md`](scrambled-php/README.md),
[`scrambled-php/RESULTS.md`](scrambled-php/RESULTS.md). The same scrambler and
transformer run a full scrambled WordPress 6.7 under Apache: see
[`encrypted-execution/wordpress`](https://github.com/encrypted-execution/wordpress).

## PHP 8.5 + Apache image (DEPRECATED: use `scrambled-php` above)

> **Deprecated.** This image uses the original Go scrambler, which scrambles only
> keywords and one symbol. It is kept published and tested for existing users,
> but it receives no new dialect fixes. Differential testing against PHP's own
> language test suite found bugs here that are fixed in `scrambled-php`:
>
> - `Foo::class` / `static::class` / `$x::class` fail ("Undefined constant"),
>   which breaks most modern frameworks
> - keyword-named members and arguments break: `$x->class`, `$obj->list()`,
>   keyword-named class constants, `f(class: ...)`
> - `"$a[list]"` in a string silently reads a different array key
>
> New deployments should use `ghcr.io/encrypted-execution/scrambled-php`.

`ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian` is the earlier
Encrypted Execution image: PHP 8.5 with Apache on Debian Bookworm, published for
`linux/amd64` and `linux/arm64`. It differs from the image above:

- **Scrambling is OFF unless you set `SCRAMBLE_ON_START=true`.** Without it the
  container runs **vanilla PHP with no injection protection**.
- With scrambling on, it generates a dialect and recompiles PHP **at container
  start** (first start takes roughly 30-60 seconds), then transforms your app.
- Mount your app at **`/vanilla-html`** (not `/var/www/html`); the entrypoint
  copies it to `/var/www/html` and transforms the copy, so your mounted files
  stay untouched.

```bash
# Protected: dialect generated at start, app transformed
docker run --rm -e SCRAMBLE_ON_START=true \
  -v "$PWD/my-php-app:/vanilla-html" -p 8080:80 \
  ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest

# UNPROTECTED (vanilla PHP, for comparison or debugging only)
docker run --rm -v "$PWD/my-php-app:/vanilla-html" -p 8080:80 \
  ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

The same applies to WordPress, Laravel, Symfony, or any other app: mount it at
`/vanilla-html` and set `SCRAMBLE_ON_START=true`.

Docker Compose, with a database:

```yaml
services:
  web:
    image: ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
    ports:
      - "8080:80"
    volumes:
      - ./my-php-app:/vanilla-html
    environment:
      - SCRAMBLE_ON_START=true   # without this, PHP is vanilla and unprotected
    depends_on:
      - db

  db:
    image: mysql:8.0
    environment:
      MYSQL_ROOT_PASSWORD: example
      MYSQL_DATABASE: myapp
    volumes:
      - db_data:/var/lib/mysql

volumes:
  db_data:
```

### Demo app

```bash
git clone https://github.com/encrypted-execution/php.git
cd php
docker run --rm -e SCRAMBLE_ON_START=true \
  -v "$PWD/examples/simple-php-app:/vanilla-html" -p 8080:80 \
  ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

Then visit `http://localhost:8080` for an interactive form with session
tracking, PHP configuration, and loaded extensions. See
`examples/simple-php-app/README.md` for details.

# Development

1. The recommended drop-in (Rust scrambler + PHP transformer, all factors) is under `/scrambled-php`; the PHP 8.5 + Apache pipeline's scrambling code is under `/encrypted-execution`
2. To produce a new PHP version (on whatever distro), you basically need to do the equivalent of:
    * Pick up that Distro+Webserver directory from upstream Docker PHP repo
    * Modify Dockerfile to import the Encrypted Execution builder image to get the tools
    * Right after building full-php, run the encrypter so that the Zend parser is scrambled
    * Rebuild. The incremental build should be fast (this is how we live-reencrypt running code so fast.)

# Wordpress

Follow the [Encrypted Wordpress](https://github.com/encrypted-execution/wordpress) repository for pre-built wordpress running on Encrypted Execution PHP.

# License

All modifications, patches, changes: when not automatically applicable under The PHP License for whatever reason, are granted under the Apache 2.0 License.

NOTE: Copyrights to all code is belong to Polyverse Corporation. This isn't a problem unless you want to relicense this.
