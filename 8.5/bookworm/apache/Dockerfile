# syntax=docker/dockerfile:1
#
# ghcr.io/encrypted-execution/php:8.5-apache-bookworm
#
# A drop-in replacement for the official php:8.5-apache-bookworm image whose
# interpreter (Apache mod_php + CLI) only understands a private, per-build
# scrambled PHP dialect. Application code mounted at /var/www/html is
# deep-copied and transformed into that dialect at container start; injected
# vanilla PHP does not parse. See README.md and engine/README.md.
#
# Build context is the REPOSITORY ROOT (the scrambler, transformer and tests in
# engine/ are shared by every <version>/<suite>/<variant> directory):
#
#   docker build -f 8.5/bookworm/apache/Dockerfile \
#       --build-arg SCRAMBLE_SEED="$(openssl rand -hex 16)" -t my-php .
#
# Stages:
#   scrambler - compile the Rust scrambler
#   vanilla   - official image + its own php source, fully built with the
#               official configure flags and CFLAGS (expensive, cached)
#   (final)   - pick the dialect, regenerate the scanner, incremental rebuild
#               (seconds), install the scrambled CLI + module as snapshots

ARG PHP_BASE=php:8.5-apache-bookworm

# ---------------------------------------------------------------------------
FROM rust:1.83-slim-bookworm AS scrambler
WORKDIR /src
COPY engine/scrambler/Cargo.toml engine/scrambler/Cargo.lock* ./
COPY engine/scrambler/src ./src
RUN cargo build --release && cp target/release/php-scrambler /php-scrambler

# ---------------------------------------------------------------------------
FROM ${PHP_BASE} AS vanilla

# Toolchain + the -dev libraries the official image was configured with.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        re2c bison gcc g++ make autoconf pkg-config file xz-utils dpkg-dev \
        apache2-dev \
        libxml2-dev libsqlite3-dev libssl-dev zlib1g-dev \
        libcurl4-openssl-dev libonig-dev libreadline-dev \
        libargon2-dev libsodium-dev \
    ; \
    rm -rf /var/lib/apt/lists/*

# Our build tree lives OUTSIDE /usr/src/php, so upstream's docker-php-source /
# docker-php-ext-install keep working unchanged in derived images (they
# extract and later delete /usr/src/php from the pristine tarball).
ENV EE_PHP_SRC=/usr/local/src/encrypted-execution/php
RUN set -eux; \
    mkdir -p "$EE_PHP_SRC"; \
    tar -Jxf /usr/src/php.tar.xz -C "$EE_PHP_SRC" --strip-components=1; \
    cd "$EE_PHP_SRC"; \
    export CFLAGS="$PHP_CFLAGS" CPPFLAGS="$PHP_CPPFLAGS" LDFLAGS="$PHP_LDFLAGS"; \
    # the official image's exact configure invocation (arch-specific flags included)
    eval "$(php -i | grep 'Configure Command =>' | sed 's/.*=> //')"; \
    make -j"$(nproc)"; \
    # pristine copies of everything the scrambler patches, so every dialect
    # build (now, and per container later) starts from clean sources
    cp -p Zend/zend_language_scanner.l Zend/zend_language_scanner.l.orig; \
    cp -p Zend/zend_API.c Zend/zend_API.c.orig

# ---------------------------------------------------------------------------
FROM vanilla

# Secure default: every factor (keywords, operators, symbols, close tag).
# An empty seed means a fresh random dialect for this build.
ARG SCRAMBLE_FACTORS=all
ARG SCRAMBLE_SEED=

COPY --from=scrambler /php-scrambler /usr/local/bin/php-scrambler
COPY engine/transformer/transform.php /usr/local/bin/ee-transform.php
COPY engine/scripts/ee-build-dialect.sh /usr/local/bin/ee-build-dialect
COPY engine/scripts/docker-ee-entrypoint.sh /usr/local/bin/docker-ee-entrypoint

# Snapshot the upstream (vanilla) interpreter. It stays live at rest, so
# derived-image builds behave exactly like upstream; the entrypoint swaps in
# the scrambled build at container start. The vanilla CLI also runs the source
# transformer (it must tokenize vanilla PHP).
RUN set -eux; \
    cp -p /usr/local/bin/php /usr/local/bin/php.vanilla; \
    cp -p /usr/lib/apache2/modules/libphp.so /usr/lib/apache2/modules/libphp.so.vanilla; \
    SCRAMBLE_FACTORS="$SCRAMBLE_FACTORS" SCRAMBLE_SEED="$SCRAMBLE_SEED" ee-build-dialect; \
    php.scrambled --version | head -1

LABEL org.opencontainers.image.source="https://github.com/encrypted-execution/php" \
      org.opencontainers.image.description="Drop-in php:8.5-apache with a private scrambled PHP dialect: injected vanilla PHP does not parse" \
      org.opencontainers.image.licenses="PHP-3.01 AND Apache-2.0"

# Secure defaults: scrambling ON, and a fresh dialect for every container
# (generated and compiled at its first start from the build tree above).
# SCRAMBLE_DIALECT=baked uses the dialect built here, for a fast start;
# SCRAMBLE_ON_START=false only to debug.
ENV SCRAMBLE_ON_START=true \
    SCRAMBLE_DIALECT=per-container
WORKDIR /var/www/html
EXPOSE 80
ENTRYPOINT ["docker-ee-entrypoint"]
CMD ["apache2-foreground"]
