#
# Encrypted Execution PHP 8.5 - Apache on Debian Bookworm
# This Dockerfile preserves the PHP build for incremental recompilation
#

# Stage 1: Build the Go scrambler
FROM golang:1.21-bookworm AS scrambler-builder
WORKDIR /build
COPY encrypted-execution/tools/scrambler/*.go encrypted-execution/tools/scrambler/go.mod ./
RUN go build -o php-scrambler scrambler.go dictionaryHandler.go randomizeString.go

# Stage 2: Main PHP image
FROM debian:bookworm-slim

# Prevent Debian's PHP packages from being installed
RUN set -eux; \
	{ \
		echo 'Package: php*'; \
		echo 'Pin: release *'; \
		echo 'Pin-Priority: -1'; \
	} > /etc/apt/preferences.d/no-debian-php

# Dependencies for phpize and build
ENV PHPIZE_DEPS="\
		autoconf \
		dpkg-dev \
		file \
		g++ \
		gcc \
		libc-dev \
		make \
		pkg-config \
		re2c \
		bison \
		flex"

# Persistent/runtime deps
RUN set -eux; \
	apt-get update; \
	apt-get install -y --no-install-recommends \
		$PHPIZE_DEPS \
		ca-certificates \
		curl \
		xz-utils \
		python3 \
		libargon2-dev \
		libcurl4-openssl-dev \
		libonig-dev \
		libreadline-dev \
		libsodium-dev \
		libsqlite3-dev \
		libssl-dev \
		libxml2-dev \
		zlib1g-dev \
		apache2 \
		apache2-dev \
	; \
	rm -rf /var/lib/apt/lists/*

# PHP configuration
ENV PHP_INI_DIR=/usr/local/etc/php
RUN set -eux; \
	mkdir -p "$PHP_INI_DIR/conf.d"; \
	mkdir -p /var/www/html; \
	chown www-data:www-data /var/www/html; \
	chmod 1777 /var/www/html

# Apache configuration
ENV APACHE_CONFDIR=/etc/apache2
ENV APACHE_ENVVARS=$APACHE_CONFDIR/envvars

RUN set -eux; \
	sed -ri 's/^export ([^=]+)=(.*)$/: ${\1:=\2}\nexport \1/' "$APACHE_ENVVARS"; \
	. "$APACHE_ENVVARS"; \
	for dir in \
		"$APACHE_LOCK_DIR" \
		"$APACHE_RUN_DIR" \
		"$APACHE_LOG_DIR" \
		"$APACHE_RUN_DIR/socks" \
	; do \
		rm -rvf "$dir"; \
		mkdir -p "$dir"; \
		chown "$APACHE_RUN_USER:$APACHE_RUN_GROUP" "$dir"; \
		chmod 1777 "$dir"; \
	done; \
	rm -rvf /var/www/html/*; \
	ln -sfT /dev/stderr "$APACHE_LOG_DIR/error.log"; \
	ln -sfT /dev/stdout "$APACHE_LOG_DIR/access.log"; \
	ln -sfT /dev/stdout "$APACHE_LOG_DIR/other_vhosts_access.log"; \
	chown -R --no-dereference "$APACHE_RUN_USER:$APACHE_RUN_GROUP" "$APACHE_LOG_DIR"

# Apache + PHP requires preforking
RUN a2dismod mpm_event && a2enmod mpm_prefork

# PHP handler configuration
RUN { \
		echo '<FilesMatch \.php$>'; \
		echo '\tSetHandler application/x-httpd-php'; \
		echo '</FilesMatch>'; \
		echo; \
		echo 'DirectoryIndex disabled'; \
		echo 'DirectoryIndex index.php index.html'; \
		echo; \
		echo '<Directory /var/www/>'; \
		echo '\tOptions -Indexes'; \
		echo '\tAllowOverride All'; \
		echo '</Directory>'; \
	} | tee "$APACHE_CONFDIR/conf-available/docker-php.conf" \
	&& a2enconf docker-php

# Build flags
ENV PHP_CFLAGS="-fstack-protector-strong -fpic -fpie -O2 -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64"
ENV PHP_CPPFLAGS="$PHP_CFLAGS"
ENV PHP_LDFLAGS="-Wl,-O1 -pie"

# PHP 8.5 GPG keys (update with actual keys)
ENV GPG_KEYS="AFD8691FDAEDF03BDF6E460563F15A9B715376CA 9D7F99A0CB8F05C8A6958D6256A97AF7600A39A6"

# PHP version
ENV PHP_VERSION=8.5.2
ENV PHP_URL="https://www.php.net/distributions/php-8.5.2.tar.xz"
ENV PHP_ASC_URL=""
ENV PHP_SHA256=""

# Download and verify PHP
RUN set -eux; \
	savedAptMark="$(apt-mark showmanual)"; \
	apt-get update; \
	apt-get install -y --no-install-recommends gnupg; \
	rm -rf /var/lib/apt/lists/*; \
	\
	mkdir -p /usr/src; \
	cd /usr/src; \
	\
	curl -fsSL -o php.tar.xz "$PHP_URL"; \
	\
	if [ -n "$PHP_ASC_URL" ]; then \
		curl -fsSL -o php.tar.xz.asc "$PHP_ASC_URL"; \
		export GNUPGHOME="$(mktemp -d)"; \
		for key in $GPG_KEYS; do \
			gpg --batch --keyserver keyserver.ubuntu.com --recv-keys "$key" || \
			gpg --batch --keyserver keys.openpgp.org --recv-keys "$key" || \
			gpg --batch --keyserver pgp.mit.edu --recv-keys "$key"; \
		done; \
		gpg --batch --verify php.tar.xz.asc php.tar.xz; \
		gpgconf --kill all; \
		rm -rf "$GNUPGHOME"; \
	fi; \
	\
	apt-mark auto '.*' > /dev/null; \
	apt-mark manual $savedAptMark > /dev/null; \
	apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false

# Extract PHP source (PRESERVE FOR INCREMENTAL BUILDS)
ENV PHP_SRC_PATH=/usr/src/php
RUN set -eux; \
	cd /usr/src; \
	tar -xf php.tar.xz; \
	mv php-${PHP_VERSION} php; \
	rm php.tar.xz

# Initial PHP build
RUN set -eux; \
	cd $PHP_SRC_PATH; \
	gnuArch="$(dpkg-architecture --query DEB_BUILD_GNU_TYPE)"; \
	debMultiarch="$(dpkg-architecture --query DEB_BUILD_MULTIARCH)"; \
	if [ ! -d /usr/include/curl ]; then \
		ln -sT "/usr/include/$debMultiarch/curl" /usr/local/include/curl; \
	fi; \
	./configure \
		--build="$gnuArch" \
		--with-config-file-path="$PHP_INI_DIR" \
		--with-config-file-scan-dir="$PHP_INI_DIR/conf.d" \
		--enable-option-checking=fatal \
		--with-mhash \
		--with-pic \
		--enable-mbstring \
		--enable-mysqlnd \
		--with-password-argon2 \
		--with-sodium=shared \
		--with-pdo-sqlite=/usr \
		--with-sqlite3=/usr \
		--with-curl \
		--with-iconv \
		--with-openssl \
		--with-readline \
		--with-zlib \
		--disable-phpdbg \
		--with-pear \
		--with-libdir="lib/$debMultiarch" \
		--disable-cgi \
		--with-apxs2 \
	; \
	make -j "$(nproc)"; \
	find -type f -name '*.a' -delete; \
	make install; \
	find /usr/local -type f -perm '/0111' -exec sh -euxc 'strip --strip-all "$@" || :' -- '{}' +; \
	cp -v php.ini-* "$PHP_INI_DIR/"; \
	pecl update-channels; \
	php --version

# Encrypted execution tools
ENV ENCRYPTED_EXECUTION_PATH=/usr/local/encrypted-execution
RUN mkdir -p $ENCRYPTED_EXECUTION_PATH

# Copy Go scrambler binary from builder stage
COPY --from=scrambler-builder /build/php-scrambler /usr/local/bin/
RUN chmod +x /usr/local/bin/php-scrambler

# Copy token-aware PHP transformer
COPY encrypted-execution/src/transformer/token-aware-transformer.php /usr/local/bin/
RUN chmod +x /usr/local/bin/token-aware-transformer.php

# Snapshot the VANILLA php binary + transformer. After scrambling, /usr/local/bin/php
# can no longer parse vanilla PHP source, so the transformer (itself vanilla PHP) must
# run under this snapshot. Kept outside /usr/local/bin and /usr/local/lib/php so the
# PEAR transform pass never rewrites it.
RUN mkdir -p $ENCRYPTED_EXECUTION_PATH/vanilla && \
    cp /usr/local/bin/php $ENCRYPTED_EXECUTION_PATH/vanilla/php && \
    cp /usr/local/bin/token-aware-transformer.php $ENCRYPTED_EXECUTION_PATH/vanilla/token-aware-transformer.php && \
    $ENCRYPTED_EXECUTION_PATH/vanilla/php -n -r 'echo "vanilla php snapshot ok\n";'

# Copy scripts
COPY encrypted-execution/tools/scrambler/run-scrambler.sh $ENCRYPTED_EXECUTION_PATH/
COPY encrypted-execution/tools/scrambler/scramble-tokens.sh $ENCRYPTED_EXECUTION_PATH/
COPY encrypted-execution/tools/scrambler/patch-lexer-symbols.sh $ENCRYPTED_EXECUTION_PATH/
COPY encrypted-execution/tools/scrambler/transform-php-file.php $ENCRYPTED_EXECUTION_PATH/
COPY encrypted-execution/scripts/recompile-php.sh $ENCRYPTED_EXECUTION_PATH/
COPY encrypted-execution/scripts/install-pear-scrambled.sh $ENCRYPTED_EXECUTION_PATH/
COPY encrypted-execution/scripts/docker-entrypoint.sh /usr/local/bin/

RUN chmod +x $ENCRYPTED_EXECUTION_PATH/*.sh /usr/local/bin/docker-entrypoint.sh

# Sodium shared module
RUN /usr/local/bin/php -r "if (extension_loaded('sodium')) { echo 'extension=sodium.so\n'; }" > $PHP_INI_DIR/conf.d/sodium.ini || true

COPY encrypted-execution/scripts/apache2-foreground /usr/local/bin/
RUN chmod +x /usr/local/bin/apache2-foreground

# Create /vanilla-html for user mounts (files copied to /var/www/html at runtime)
RUN mkdir -p /vanilla-html && \
    chown www-data:www-data /vanilla-html && \
    chmod 755 /vanilla-html

# Note: Mount your application files to /vanilla-html (NOT /var/www/html)
# The entrypoint will copy /vanilla-html -> /var/www/html and transform if scrambling is enabled
VOLUME ["/vanilla-html"]

WORKDIR /var/www/html
EXPOSE 80

LABEL org.opencontainers.image.description="DEPRECATED: use ghcr.io/encrypted-execution/scrambled-php. Original Go-scrambler PHP 8.5 + Apache image; known dialect bugs (e.g. ::class) are not fixed here." \
      org.opencontainers.image.source="https://github.com/encrypted-execution/php"
ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["apache2-foreground"]
