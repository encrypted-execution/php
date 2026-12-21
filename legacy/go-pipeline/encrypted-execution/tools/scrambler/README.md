# PHP Token Scrambler (Go Implementation)

This is the context-aware Go implementation of the PHP token scrambler, ported from the original `encrypted-execution/php` repository.

## Why Go Instead of Bash?

The bash version (`scramble-tokens.sh`) uses simple `sed` replacement which is too aggressive and breaks the lex/yacc syntax. The Go implementation:

- ✅ Only replaces tokens in quoted strings after specific markers (e.g., `<ST_IN_SCRIPTING>`)
- ✅ Preserves lex/yacc grammar syntax
- ✅ Handles character tokens separately
- ✅ Uses regex patterns for exact replacement contexts
- ✅ Properly handles both scanner and parser files

## Building

```bash
cd /Users/archisgore/github/encrypted-execution/php-v2/tools/scrambler
./build.sh
```

This creates the `php-scrambler` binary in the current directory.

## Usage

### Basic Usage (Generate New Dictionary)

```bash
export PHP_SRC_PATH=/usr/src/php
./php-scrambler
```

This will:
1. Scramble tokens in `$PHP_SRC_PATH/Zend/zend_language_scanner.l`
2. Scramble tokens in `$PHP_SRC_PATH/Zend/zend_language_parser.y`
3. Generate dictionary at `/var/lib/encrypted-execution/token-map.json`

### Using Existing Dictionary

```bash
export PHP_SRC_PATH=/usr/src/php
./php-scrambler --dict=/var/lib/encrypted-execution/token-map.json
```

### Disable Character Token Scrambling

```bash
export PHP_SRC_PATH=/usr/src/php
./php-scrambler --chars=false
```

## How It Works

1. **Context-Aware Scanning**: Scans the lex file line-by-line looking for `<ST_IN_SCRIPTING>` prefix
2. **Quoted String Replacement**: Only replaces keywords within quoted strings using the `inMatchingQuotes` function
3. **Parser Token Handling**: Processes yacc file looking for `%token T_` declarations
4. **Character Token Scrambling**: Separately handles special character operators like `(`, `)`, `]`, etc.
5. **Dictionary Persistence**: Saves/loads token mappings as JSON for consistent scrambling

## Key Features

### Quote-Aware Replacement

The `inMatchingQuotes` function properly tracks single and double quotes to only replace content within quoted strings:

```go
func inMatchingQuotes(line []byte, operator QuotedStringOperator) []byte {
    // Tracks quote state and only applies operator within quotes
    // Preserves all syntax outside of quoted strings
}
```

### Keyword Regex

Uses a comprehensive regex to match PHP keywords:

```go
var KeywordsRegex = regexp.MustCompile(
    "[^a-zA-Z0-9]((a(bstract|nd|rray|s))|" +
    "(b(inary|reak|ool(ean)?))|" +
    // ... all PHP keywords
)
```

### Special Character Handling

Scrambles operator characters like `(`, `)`, `]`, `-`, `~`, `^`, `&`, `@`, `!`, `|`, `+`, `:`, `=`, `,`, `%` while avoiding problematic characters like `[`, `.`, `>`, `<`, `?`, `$`, `/`, `*`.

## Integration with Docker Build

### Option 1: Multi-Stage Build (Recommended)

Add to your Dockerfile:

```dockerfile
# Build scrambler
FROM golang:1.21-bookworm AS scrambler-builder
WORKDIR /build
COPY tools/scrambler/*.go tools/scrambler/go.mod ./
RUN go build -o php-scrambler scrambler.go dictionaryHandler.go randomizeString.go

# Main PHP image
FROM debian:bookworm-slim
# ... your existing PHP build steps ...

# Copy scrambler binary
COPY --from=scrambler-builder /build/php-scrambler /usr/local/bin/

# Run scrambler before PHP recompilation
RUN export PHP_SRC_PATH=/usr/src/php && \
    php-scrambler && \
    cd /usr/src/php && \
    make -j$(nproc)
```

### Option 2: Local Build

Build locally and copy:

```bash
cd tools/scrambler
./build.sh
# Binary available at tools/scrambler/php-scrambler
```

## Files

- `scrambler.go` - Main scrambling logic and line scanning
- `dictionaryHandler.go` - Token dictionary management and regex patterns
- `randomizeString.go` - Cryptographically secure random token generation
- `go.mod` - Go module definition
- `build.sh` - Build script
- `scramble-tokens.sh` - Legacy bash version (not recommended for production)

## Differences from Original

- Updated dictionary path to `/var/lib/encrypted-execution/token-map.json` (consistent with bash version)
- Added directory creation for dictionary path
- Otherwise identical to original implementation

## Testing

After building PHP with scrambled tokens:

```bash
# Test basic PHP
php --version

# Test a simple PHP script
echo '<?php echo "Hello World\n"; ?>' > test.php
php test.php
```

If the tokens were scrambled correctly, PHP should work normally but the keywords in the source won't match standard PHP keywords.

## Troubleshooting

### "No PHP Source Path Found"

Set the `PHP_SRC_PATH` environment variable:

```bash
export PHP_SRC_PATH=/usr/src/php
```

### Flex/Bison Errors After Scrambling

This usually means the context-aware replacement failed. Check:

1. Are you using the Go implementation (not the bash script)?
2. Is `PHP_SRC_PATH` pointing to the correct source directory?
3. Do the lex/yacc files exist at `$PHP_SRC_PATH/Zend/`?

### Build Fails

Ensure Go 1.21 or later is installed:

```bash
go version
```

## License

Copyright (c) 2020 Polyverse Corporation
Copyright (c) 2026 Encrypted Execution
