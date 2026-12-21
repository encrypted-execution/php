# Simple PHP Demo App

A self-contained demo application that showcases PHP functionality with Encrypted Execution.

## Features

- **Interactive Form**: Test PHP form handling with POST requests
- **Session Management**: Demonstrates session tracking with visit counter
- **PHP Info Display**: Shows PHP version, loaded extensions, and configuration
- **Visual Design**: Modern, responsive UI with gradient styling
- **Status Indicators**: Real-time display of PHP functionality

## Quick Start

### Run Locally (Development)

```bash
docker run --rm -v ./examples/simple-php-app:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

Then visit: http://localhost:8080

**Important**: Mount your application files to `/vanilla-html` (NOT `/var/www/html`). The container automatically copies files from `/vanilla-html` to `/var/www/html` at startup.

### Run with Scrambling (Production)

```bash
docker run --rm -e SCRAMBLE_ON_START=true -v ./examples/simple-php-app:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

**Note**: First startup takes ~30-60 seconds for scrambling and transforming your app files.

### Run from Repository Root

If you've cloned the repository:

```bash
cd /path/to/encrypted-execution-php
docker run --rm -v ./examples/simple-php-app:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

## What It Demonstrates

### 1. Form Processing
- Submit your name to see PHP handle POST requests
- HTML escaping for security
- Dynamic content generation

### 2. Session Management
- Visit counter increments on each page load
- Session ID verification
- Persistent state across requests

### 3. PHP Configuration
- Current PHP version display
- Loaded extensions count
- SAPI information
- Extension list with tags

### 4. System Status
- All features tested and verified
- Visual confirmation of working PHP

## Files

- `index.php` - Main application file (single-file app)
- `README.md` - This file

## Testing

This app is perfect for testing:

1. **Basic PHP Functionality**: Forms, sessions, functions all work
2. **Scrambled PHP**: Run with `SCRAMBLE_ON_START=true` to verify scrambling doesn't break functionality
3. **Performance**: Fast response times even with scrambling
4. **Extensions**: Verify all PHP extensions loaded correctly

## Customization

The app is intentionally simple (single file) for easy modification:

- Add database connectivity by extending with MySQLi or PDO
- Add more interactive features
- Customize styling in the `<style>` section
- Add API endpoints for testing

## Screenshot

When running, you'll see:
- Purple gradient header with title
- Interactive name form
- Session visit counter
- PHP version and configuration
- List of loaded extensions
- System status checklist

## Troubleshooting

### Container exits immediately
```bash
docker logs <container-id>
```

### Permission issues
Ensure the volume mount path is correct and accessible.

### Port already in use
Change `-p 8080:80` to `-p 8081:80` (or any free port).

## Next Steps

Once this works, try:
- Mounting your own PHP application
- Using with WordPress or Laravel
- Adding a database container with Docker Compose
- Enabling scrambling for production testing

## License

Part of the Encrypted Execution PHP project. See parent LICENSE.
