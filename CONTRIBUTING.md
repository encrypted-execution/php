# Contributing to this repository

Unlike upstream docker-library/php, the Dockerfiles here are written by hand
(there are no templates). The layout mirrors upstream so that versions and
variants can sit side by side:

- `<version>/<suite>/<variant>/Dockerfile`, e.g. `8.5/bookworm/apache/Dockerfile`,
  builds `ghcr.io/encrypted-execution/php:<version>-<variant>-<suite>`
  `FROM php:<version>-<variant>-<suite>`. The build context is the repository
  root: `docker build -f 8.5/bookworm/apache/Dockerfile .`
- `engine/` is shared by every version directory: the scrambler, the source
  transformer, the entrypoint, the tests and the differential-test corpus.
- `legacy/go-pipeline/` is the deprecated Go-scrambler image; it only gets
  fixes that keep its existing users working.

## Adding a PHP version

1. Copy an existing version directory (e.g. `8.5/bookworm/apache`) and change
   `PHP_BASE`.
2. Build it. The scrambler runs with `--strict`, so if the Zend scanner or
   `zend_API.c` moved in that version the build fails and names the patch site;
   fix the anchor in `engine/scrambler/src/main.rs` without changing the output
   for the versions already supported.
3. Generate per-version expectations and divergences, and review every entry:
   - `engine/difftest/cases.sh --update` (writes `NAME.expect-<major.minor>`
     only where vanilla output changed);
   - run `engine/difftest/zend-diff.sh`, and list each mismatch in
     `engine/difftest/zend-known-divergences-<major.minor>.txt` only if it is a
     by-design category (see `engine/README.md`, Limitations).
4. Add the version to `VERSIONS` in `.github/workflows/pr-validation.yml` and
   `engine-validation.yml`, to the `version` matrices in `php-publish.yml`, and
   to the tags table in the README.

## Tests

All test scripts take an already-built image:

```bash
docker build -f 8.5/bookworm/apache/Dockerfile -t ee-php:dev .
IMG=ee-php:dev engine/tests/apache-test.sh
IMG=ee-php:dev engine/tests/dropin-test.sh
IMG=ee-php:dev engine/tests/validate.sh
docker run --rm -v "$PWD/engine/difftest:/difftest:ro" ee-php:dev /difftest/cases.sh
docker run --rm -v "$PWD/engine/difftest:/difftest:ro" -v /tmp/z:/results ee-php:dev /difftest/zend-diff.sh
```

`PORT_BASE` (default 18700) and `CNAME_PREFIX` (default `php85-`) choose the
host ports and container names the HTTP tests use.
