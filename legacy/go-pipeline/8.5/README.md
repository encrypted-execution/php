> # SECURITY WARNING — NO INJECTION-PROTECTION ASSURANCE
>
> **DO NOT RELY ON THIS LEGACY IMAGE FOR INJECTION PROTECTION.** This is the
> original Go-scrambler image
> (`ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian`), not the current
> `ghcr.io/encrypted-execution/php` image. Incomplete lexical coverage permits
> execution through short-echo tags and backticks. The container logs its token
> dictionary and gives the dictionary broad permissions. Its Dockerfile also
> downloads old PHP source without a checksum or signature. Existing published
> images are left available for migration, but automatic image/build-tools
> publication is retired and mutable tags will no longer be updated. Migrate to
> `ghcr.io/encrypted-execution/php:8.5-apache` (see the top-level README). The
> historical material below is not a production-security claim. Paths below are
> relative to `legacy/go-pipeline/`.

# PHP 8.5 with Encrypted Execution

This directory contains the historical PHP 8.5.2 Go-pipeline experiment. It
is not complete injection protection; see the security warning above.

- **Go-based Token Scrambler**: Scrambles a limited set of PHP keywords
- **Parser-Level Experiment**: PHP recompiled with scrambled keywords
- **PEAR/PECL Transformation**: Historical keyword transformation support
- **Unsafe for production protection**: Regression tests do not close the documented bypasses

## Key Features

### 1. Go Token Scrambler
- **Context-aware replacement**: Only replaces tokens within quoted strings after specific markers (`<ST_IN_SCRIPTING>`, `%token T_`)
- **re2c compatible**: Uses PHP's actual lexer generator (not flex)
- **Cryptographically secure**: Random token generation using crypto/rand (6-15 characters)
- **Character scrambling disabled by default**: Prevents corruption of lex files
- **Idempotent**: Pristine files preserved and restored before each scramble

### 2. Automatic File Transformation
- **Python transformer**: Uses word-boundary regex for safe keyword replacement
- **PEAR transformation**: ~200-300 PEAR files transformed after PHP scrambling
- **Application transformation**: All PHP files in `/var/www/html` automatically transformed when scrambling is enabled
- **Limited coverage**: Short-echo/backtick bypasses and other lexical gaps remain

### 3. Build Process
- **Multi-stage Docker build**: golang:1.21-bookworm builder + debian:bookworm-slim runtime
- **Incremental compilation**: Preserves .o files for fast rebuilds (~40 seconds)
- **PEAR handled correctly**: Installed with vanilla PHP, transformed after scrambling

## Quick Start: Running Your PHP Website

This container works exactly like standard PHP Docker images, but mount your PHP application to `/vanilla-html` instead of `/var/www/html`:

**Important**: Mount to `/vanilla-html` - the container automatically copies and transforms your files at startup.

### Simple PHP Site

```bash
docker run --rm -v ./my-php-app:/vanilla-html -p 8080:80 encrypted-php:8.5-apache
```

### With Scrambling Enabled (Historical Experiment Only)

```bash
docker run --rm -e SCRAMBLE_ON_START=true -v ./my-php-app:/vanilla-html -p 8080:80 encrypted-php:8.5-apache
```

**First startup**: ~30-60 seconds for scrambling and transforming your application files
**Subsequent starts**: Instant (without `SCRAMBLE_ON_START`)

Your mounted files in `/vanilla-html` remain untouched - transformations happen on internal copies.

### WordPress Example

```bash
docker run --rm -v ./wordpress:/vanilla-html -p 8080:80 encrypted-php:8.5-apache
```

### Laravel Example

```bash
docker run --rm -v ./my-laravel-app:/vanilla-html -p 8080:80 encrypted-php:8.5-apache
```

### Test with phpinfo

```bash
mkdir test-app
echo "<?php phpinfo(); ?>" > test-app/index.php
docker run --rm -v ./test-app:/vanilla-html -p 8080:80 encrypted-php:8.5-apache
```

Visit `http://localhost:8080` to see PHP information.

### Docker Compose Example

```yaml
services:
  web:
    image: encrypted-php:8.5-apache
    ports:
      - "8080:80"
    volumes:
      - ./my-php-app:/vanilla-html
    environment:
      - SCRAMBLE_ON_START=false  # Historical experiment only; not injection protection
    depends_on:
      - db

  db:
    image: mysql:8.0
    environment:
      MYSQL_ROOT_PASSWORD: example
      MYSQL_DATABASE: myapp
```

## Directory Structure

```
8.5/
├── bookworm/
│   ├── apache/         # Apache SAPI variant
│   │   └── Dockerfile
│   └── cli/            # CLI SAPI variant (future)
└── README.md           # This file
```

## Build

```bash
cd 8.5/bookworm/apache
docker build -t encrypted-php:8.5-apache .
```

## Run

### With Scrambling (Historical Experiment Only)

```bash
docker run -e SCRAMBLE_ON_START=true -p 8080:80 encrypted-php:8.5-apache
```

Wait ~100 seconds for:
1. Token scrambling (~1 sec)
2. PHP recompilation (~40 sec)
3. PEAR transformation (~5 sec)
4. Apache start

### Without Scrambling (Development/Testing)

```bash
docker run -p 8080:80 encrypted-php:8.5-apache
```

## Technical Details

### Scrambler Files
Located in `/encrypted-execution/tools/scrambler/`:

- `scrambler.go` - Main scrambling logic with line scanning
- `dictionaryHandler.go` - Token dictionary management and regex patterns
- `randomizeString.go` - Cryptographically secure random token generation
- `run-scrambler.sh` - Wrapper script with pristine file restoration
- `transform-php.py` - Python transformer for PEAR files
- `go.mod` - Go module definition

### Scripts
Located in `/encrypted-execution/scripts/`:

- `docker-entrypoint.sh` - Container entrypoint that:
  - Copies `/vanilla-html` to `/var/www/html`
  - Runs scrambler if SCRAMBLE_ON_START=true
  - Automatically transforms application PHP files to use scrambled keywords
- `recompile-php.sh` - PHP recompilation with re2c/bison
- `install-pear-scrambled.sh` - PEAR transformation script
- `apache2-foreground` - Apache startup script

### Key Fixes from PHP 8.4

1. **Used re2c instead of flex**: PHP uses re2c (not flex) for lexer generation
2. **Disabled character token scrambling by default**: Prevents lex file corruption
3. **Made checkTokens() precise**: Only matches exact "TOKENS" macro definition
4. **Skip PEAR during recompilation**: Avoids chicken-egg problem
5. **Transform PEAR after scrambling**: Python script transforms all PEAR files

### Verification

Test that scrambling works:

```bash
docker exec <container> php -r 'echo "test";' 2>&1 | head -5
```

Should fail with: `Parse error: syntax error, unexpected double-quoted string "test"`

This proves the PHP parser no longer recognizes regular keywords.

## Documentation

Comprehensive documentation from the development process is available in the php-v2 reference directory:

- `PEAR_SUCCESS.md` - Complete PEAR implementation details
- `SUCCESS.md` - PHP 8.5 scrambling success documentation
- `SCRAMBLER_FIX.md` - Detailed scrambler fix documentation
- `BUILD_TEST_RESULTS.md` - Build and test results

## Performance

| Operation | Time | Notes |
|-----------|------|-------|
| Token scrambling | ~1 sec | Go-based, cryptographically secure |
| PHP recompilation | ~25 sec | Incremental build |
| PEAR transformation | ~3 sec | ~200-300 files |
| Application transformation | <1 sec | Your PHP files |
| **Total startup** | **~30-60 sec** | With SCRAMBLE_ON_START=true |

## Status

✅ **PHP 8.5.2**: Works perfectly
✅ **Keyword Scrambling**: 71 keywords scrambled
✅ **Token Dictionary**: Generated with secure random
✅ **Scrambled PHP Binary**: Rejects unscrambled code
✅ **PEAR Transformation**: All files transformed
✅ **PEAR Functionality**: pear/pecl commands work
⛔ **Retired for publication and unsafe as an injection defense**: migrate to the current `php` image

## License

See parent LICENSE file. All modifications are Apache 2.0 licensed.
