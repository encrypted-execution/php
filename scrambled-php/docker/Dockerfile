# syntax=docker/dockerfile:1
#
# scrambled-php: a drop-in replacement for the official php image that builds
# a per-build scrambled PHP dialect into the interpreter.
#
# Build stages:
#   rustc    - compile the Rust scrambler (dictionary gen + lexer/grammar patch)
#   vanilla  - FROM official php, extract source, full build (CACHED, expensive)
#   scrambled- apply scrambler, regenerate scanner/parser, incremental recompile
#
# The `vanilla` stage is independent of the scrambler sources, so editing the
# scrambler only re-runs the cheap incremental `scrambled` stage.

ARG PHP_BASE=php:8.3-cli-bookworm

# ---------------------------------------------------------------------------
FROM rust:1.83-slim-bookworm AS rustc
WORKDIR /src
COPY scrambler/Cargo.toml scrambler/Cargo.lock* ./
COPY scrambler/src ./src
RUN cargo build --release && cp target/release/php-scrambler /php-scrambler

# ---------------------------------------------------------------------------
FROM ${PHP_BASE} AS vanilla

# Build toolchain + the -dev libs the official php:8.3 image was configured with.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        re2c bison gcc g++ make autoconf pkg-config file xz-utils \
        libxml2-dev libsqlite3-dev libssl-dev zlib1g-dev \
        libcurl4-openssl-dev libonig-dev libreadline-dev \
        libargon2-dev libsodium-dev \
    ; \
    rm -rf /var/lib/apt/lists/*

# Unpack the exact source the official image shipped.
RUN docker-php-source extract
WORKDIR /usr/src/php

# Full vanilla build using the official image's own configure flags, so the
# resulting interpreter is binary-faithful to upstream. re2c/bison are present
# now, so the generated Makefile learns how to regenerate scanner/parser.
RUN set -eux; \
    eval "$(php -i | grep 'Configure Command =>' | sed 's/.*=> //')"; \
    make -j"$(nproc)"; \
    # snapshot pristine lexer/grammar so the scrambler always resets from clean
    cp Zend/zend_language_scanner.l  Zend/zend_language_scanner.l.orig; \
    cp Zend/zend_language_parser.y   Zend/zend_language_parser.y.orig

# ---------------------------------------------------------------------------
FROM vanilla AS scrambled

# Secure default: every factor (keywords, operators, symbols, close tag).
ARG SCRAMBLE_FACTORS=all
ARG SCRAMBLE_SEED=

COPY --from=rustc /php-scrambler /usr/local/bin/php-scrambler
COPY transformer/transform.php /usr/local/bin/ee-transform.php

# Snapshot the pristine (vanilla) interpreter BEFORE recompiling. The source
# transformer must tokenize vanilla PHP with a vanilla lexer (token_get_all),
# then emit scrambled lexemes; the scrambled interpreter only ever executes
# already-transformed code. Keeping both binaries is the crux of the design.
RUN cp -p /usr/local/bin/php /usr/local/bin/php.vanilla

# Patch the scanner for a fresh per-build dialect and emit the token map.
# We rename only terminal lexemes in the scanner (.l); the grammar's token IDs
# (T_IF, T_OBJECT_OPERATOR, ...) are unchanged, so the parser (.y) and its
# generated files are left intact -- only the scanner is regenerated. Using
# PHP's exact re2c invocation (from its own Makefile) avoids the relative-vs-
# absolute dependency mismatch that breaks a naive `rm generated && make`.
RUN set -eux; \
    cd /usr/src/php; \
    cp Zend/zend_language_scanner.l.orig Zend/zend_language_scanner.l; \
    mkdir -p /var/lib/encrypted-execution; \
    php-scrambler \
        --php-src /usr/src/php \
        --factors "${SCRAMBLE_FACTORS}" \
        ${SCRAMBLE_SEED:+--seed "${SCRAMBLE_SEED}"} \
        --out /var/lib/encrypted-execution/token-map.json; \
    re2c --no-generation-date --case-inverted -cbdFt Zend/zend_language_scanner_defs.h \
        -oZend/zend_language_scanner.c Zend/zend_language_scanner.l; \
    make -j"$(nproc)"; \
    make install-cli >/dev/null; \
    php --version

# ---------------------------------------------------------------------------
# Runnable drop-in image. App is mounted at /var/www/html; the entrypoint
# deep-copies, scrambles in place, and serves the copy (scrambling ON, the
# default), or serves it directly with vanilla PHP when SCRAMBLE_ON_START=false
# (loud warning). See scripts/docker-entrypoint.sh.
FROM scrambled AS dropin
LABEL org.opencontainers.image.source="https://github.com/encrypted-execution/php" \
      org.opencontainers.image.description="Drop-in PHP with a per-build scrambled dialect: injected vanilla PHP does not parse" \
      org.opencontainers.image.licenses="PHP-3.01 AND Apache-2.0"
COPY scripts/docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh; \
    mkdir -p /var/www/html
WORKDIR /var/www/html
EXPOSE 80
# Secure default: scrambling ON. Set SCRAMBLE_ON_START=false only to debug.
ENV SCRAMBLE_ON_START=true
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["serve"]
