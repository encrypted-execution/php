# Encrypted Execution PHP Examples

This directory contains example applications demonstrating how to use Encrypted Execution PHP.

## Available Examples

### 1. Simple PHP Demo App

**Location**: `simple-php-app/`

A self-contained, single-file PHP application that demonstrates:
- Interactive form handling with POST requests
- Session management and tracking
- PHP configuration display
- Extension listing
- Modern, responsive UI

**Quick Start:**
```bash
docker run --rm -v ./examples/simple-php-app:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

Visit: http://localhost:8080

**Important**: Mount your application to `/vanilla-html` (NOT `/var/www/html`). Files are automatically copied and transformed at startup.

See `simple-php-app/README.md` for detailed documentation.

## Running Examples

All examples follow the same pattern:

### Development Mode (No Scrambling)
```bash
docker run --rm -v ./examples/<example-name>:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

### Production Mode (With Scrambling)
```bash
docker run --rm -e SCRAMBLE_ON_START=true -v ./examples/<example-name>:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

## Using Examples for Testing

The `simple-php-app` is used by our test suite (`test.sh`) to verify:
- Basic PHP functionality
- Form processing
- Session handling
- Scrambled PHP operation
- HTTP response codes

## Creating Your Own Example

To add a new example:

1. Create a new directory under `examples/`
2. Add your PHP application files
3. Create a README.md explaining the example
4. Test with both scrambled and non-scrambled modes

Example structure:
```
examples/
└── your-example/
    ├── index.php
    ├── README.md
    └── (other files)
```

## Common Use Cases

### WordPress
Mount an existing WordPress installation:
```bash
docker run --rm -v ./wordpress:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

### Laravel
Mount a Laravel application:
```bash
docker run --rm -v ./my-laravel-app:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

### Custom App
Any PHP application works:
```bash
docker run --rm -v ./my-custom-app:/vanilla-html -p 8080:80 ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

## Tips

1. **Port Conflicts**: If port 8080 is in use, change to any free port: `-p 8081:80`
2. **Permissions**: Ensure your application directory has correct permissions
3. **Database**: Use Docker Compose for apps requiring a database (see examples in main README)
4. **Debugging**: Check logs with `docker logs <container-id>`
5. **Scrambling Time**: First startup with `SCRAMBLE_ON_START=true` takes ~100 seconds

## Troubleshooting

### Container exits immediately
```bash
# Check logs
docker ps -a  # Find container ID
docker logs <container-id>
```

### Permission denied
```bash
# Ensure mount path exists and is accessible
ls -la ./examples/simple-php-app
```

### Can't connect to http://localhost:8080
```bash
# Check container is running
docker ps

# Check port mapping
docker port <container-id>

# Test from command line
curl http://localhost:8080
```

## Contributing Examples

We welcome contributions! To add an example:

1. Ensure it's self-contained and well-documented
2. Test with both modes (scrambled and non-scrambled)
3. Include a README.md with clear instructions
4. Keep dependencies minimal
5. Submit a pull request

## License

All examples are part of the Encrypted Execution PHP project and follow the same license. See parent LICENSE file.
