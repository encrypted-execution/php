# GitHub Actions Workflows

This document describes the GitHub Actions workflows in this repository.

## Active Workflows

### 1. Publish Encrypted Execution Tools
**File**: `.github/workflows/build-tools-publish.yml`
**Trigger**: Push to `main` branch
**Purpose**: Builds and publishes the legacy builder image with scrambler tools

**What it does**:
- Builds Docker image from `encrypted-execution/Dockerfile`
- Publishes to `ghcr.io/encrypted-execution/php-encrypted-execution-builder`
- Includes Go-based scrambler and transformer tools

**Status**:
- ✅ Updated to use latest action versions (checkout@v4, docker/login@v3)
- ✅ Updated src/scrambler with PHP 8.5 compatible Go files
- ℹ️ This is legacy - PHP 8.5 uses inline multi-stage build instead

### 2. Publish 8.5 Apache on Debian Bookworm
**File**: `.github/workflows/8.5-apache-publish.yml`
**Trigger**:
- Push to `main` branch (paths: `8.5/**`, `encrypted-execution/**`, `examples/**`, workflow file)
- After successful completion of "Publish Encrypted Execution Tools" workflow

**What it does**:
1. Builds PHP 8.5 Apache Docker image from `8.5/bookworm/apache/Dockerfile`
2. Pushes to `ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian`
3. Tags with git SHA and `latest`
4. Runs comprehensive test suite using `test.sh`

**Tests run**:
- ✅ Demo app runs without scrambling
- ✅ HTTP 200 response verification
- ✅ PHP 8.5.2 version check
- ✅ Demo app with `SCRAMBLE_ON_START=true` (~100 second test)
- ✅ Keyword scrambling verification (regular PHP syntax rejected)
- ✅ PEAR functionality test
- ✅ PHP CLI and Apache operational tests

**Status**:
- ✅ New workflow for PHP 8.5
- ✅ Uses updated action versions
- ✅ Tests with demo app from `examples/simple-php-app/`
- ✅ Comprehensive end-to-end testing

## Removed Workflows

### ❌ Publish 8.4 Apache on Debian Bookworm
**Previously**: `.github/workflows/8.4-apache-publish.yml`
**Removed**: PHP 8.4 support has been completely removed in favor of PHP 8.5

## Architecture Changes

### Old Approach (PHP 8.4)
- External builder image with tools
- Separate workflow-test.sh testing transformer approach
- Two-stage process: build tools, then build PHP

### New Approach (PHP 8.5)
- **Multi-stage Docker build**: Builds Go scrambler inline
- **No external builder dependency**: Self-contained Dockerfile
- **Improved scrambler**: PHP 8.5 compatible with re2c support
- **Better tests**: Uses demo app from `examples/simple-php-app/`
- **Faster builds**: No dependency on external images

## Key Files

### Publish Scripts
- `8.5/bookworm/apache/publish-image.sh` - Builds and pushes PHP 8.5 Apache image
- `encrypted-execution/publish-image.sh` - Builds and pushes legacy builder image

### Test Scripts
- `test.sh` (root) - Comprehensive test suite for PHP 8.5
  - Tests basic functionality
  - Tests scrambling with ~100 second wait
  - Verifies keyword scrambling works
  - Tests PEAR, CLI, Apache

- `encrypted-execution/tools/test/workflow-test.sh` (legacy)
  - Tests builder image and transformer approach
  - No longer used by PHP 8.5 workflow

### Source Files
- `encrypted-execution/tools/scrambler/` - Current Go scrambler (PHP 8.5 compatible)
  - `scrambler.go` - Main logic with context-aware replacement
  - `dictionaryHandler.go` - Token dictionary management
  - `randomizeString.go` - Cryptographic random generation
  - `go.mod` - Go module definition

- `encrypted-execution/src/scrambler/` - Legacy builder image copy
  - Updated to match tools/scrambler for PHP 8.5 compatibility

## Workflow Dependencies

```
On Push to main:
├── Publish Encrypted Execution Tools (legacy)
│   └── Builds ghcr.io/encrypted-execution/php-encrypted-execution-builder
│
└── Publish 8.5 Apache on Debian Bookworm
    ├── Triggers on encrypted-execution changes OR workflow completion
    ├── Builds ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian
    └── Runs test.sh with demo app
```

## Testing Locally

### Test the Build
```bash
cd 8.5/bookworm/apache
./publish-image.sh
```

### Run Tests
```bash
# From repository root
./test.sh latest  # or specific image tag
```

### Test Individual Components
```bash
# Test builder image
cd encrypted-execution
./publish-image.sh

# Test demo app manually
docker run --rm -v ./examples/simple-php-app:/var/www/html -p 8080:80 \
  ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

## Troubleshooting

### Build Failures

**Issue**: Multi-stage build fails
**Solution**: Ensure `tools/scrambler/*.go` files exist and go.mod is valid

**Issue**: Test suite times out
**Solution**: Increase timeout in workflow (currently 120 seconds for scrambling)

### Publishing Failures

**Issue**: Permission denied when pushing to ghcr.io
**Solution**: Ensure GITHUB_TOKEN has package write permissions (configured in workflow)

**Issue**: Image tag conflicts
**Solution**: Each push creates unique SHA-tagged image plus latest tag

### Test Failures

**Issue**: Demo app returns non-200
**Solution**: Check if Apache started correctly, view logs in workflow

**Issue**: Scrambling verification fails
**Solution**: Check if PHP recompilation completed, verify token dictionary generated

## Migration Notes

### From PHP 8.4 to PHP 8.5

Changes made:
1. ✅ Removed `.github/workflows/8.4-apache-publish.yml`
2. ✅ Created `.github/workflows/8.5-apache-publish.yml`
3. ✅ Updated builder image Go files for PHP 8.5 compatibility
4. ✅ Created new test suite with demo app
5. ✅ Updated action versions (checkout@v4, docker/login@v3)
6. ✅ Changed from 8.4 to 8.5 in all references

## Badge Updates

Update README.md badges to point to new workflow:

**Old**:
```markdown
[![Publish 8.4 Apache on Debian Bookworm](https://github.com/encrypted-execution/php/actions/workflows/8.4-apache-publish.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/8.4-apache-publish.yml)
```

**New** (already updated):
```markdown
[![Publish 8.5 Apache on Debian Bookworm](https://github.com/encrypted-execution/php/actions/workflows/8.5-apache-publish.yml/badge.svg)](https://github.com/encrypted-execution/php/actions/workflows/8.5-apache-publish.yml)
```

## Future Improvements

Potential enhancements:
- Add workflow for CLI variant when available
- Add integration tests with WordPress
- Add performance benchmarks in CI
- Consider removing legacy builder image workflow
- Add security scanning to workflow
- Add automatic release tagging

## License

All workflows and scripts follow the repository license. See parent LICENSE file.
