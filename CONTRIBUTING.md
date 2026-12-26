# Contributing to this repository

As upstream docker-library/php, the per-variant Dockerfiles are GENERATED from
one template, and the layout mirrors upstream so that versions and suites sit
side by side:

- `Dockerfile.template` is the only Dockerfile to edit; `./apply-templates.sh`
  writes `<version>/<suite>/apache/Dockerfile` for every existing directory
  (`%%VERSION%%`, `%%SUITE%%`). CI (`./apply-templates.sh --check`) fails if a
  generated file is out of date.
- `<version>/<suite>/apache/Dockerfile`, e.g. `8.5/trixie/apache/Dockerfile`,
  builds `ghcr.io/encrypted-execution/php:<version>-apache-<suite>`
  `FROM php:<version>-apache-<suite>`. The build context is the repository
  root: `docker build -f 8.5/trixie/apache/Dockerfile .`
- `engine/` is shared by every version directory: the scrambler, the source
  transformer, the entrypoint, the tests and the differential-test corpus.
- `legacy/go-pipeline/` is the deprecated Go-scrambler image. Its publication
  workflows are retired: it must not be relied upon for injection protection,
  and its execution pipeline should not receive new hardening work. Existing
  published images and user content are untouched.

## Updating the pinned official PHP base

Every generated active variant has an overridable default of the form
`php:<version>-apache-<suite>@sha256:<digest>` (the official multi-architecture
registry index, not one architecture's manifest). To update it deliberately:

1. Inspect the new upstream index and review the upstream change:

   ```bash
   docker buildx imagetools inspect php:8.5-apache-trixie \
     --format '{{json .Manifest}}' | jq -r .digest
   docker buildx imagetools inspect php:8.5-apache-bookworm \
     --format '{{json .Manifest}}' | jq -r .digest
   ```

2. Replace the matching version/suite entry in `apply-templates.sh`; run
   `./apply-templates.sh` and commit both generated Dockerfiles exactly as
   regenerated. Do not change a generated file alone or restore a floating tag.
3. Build and run the normal validation suites. A builder can test a controlled
   upstream reference without changing the repository's reviewed default:
   `docker build --build-arg PHP_BASE=php:8.5-apache-trixie@sha256:... ...`.

Adding a version/suite directory also requires adding its reviewed digest entry;
the generator intentionally fails rather than silently reusing another tag.

## Adding a PHP version

1. `mkdir -p <version>/<suite>/apache && ./apply-templates.sh` (one directory
   per upstream suite: today trixie and bookworm).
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
4. PR validation picks up every `[0-9]*/*/apache` directory by itself (inside
   the existing jobs, so the required check names do not change). Add the
   version / suite to the `version` / `suite` matrices in `php-publish.yml`
   (and `LATEST` / `DEFAULT_SUITE` there if it is the newest), and to the tags
   table in the README.

## Tests

All test scripts take an already-built image:

```bash
docker build -f 8.5/trixie/apache/Dockerfile -t ee-php:dev .
IMG=ee-php:dev engine/tests/apache-test.sh
IMG=ee-php:dev engine/tests/per-container-test.sh
IMG=ee-php:dev engine/tests/secrecy-test.sh
IMG=ee-php:dev engine/tests/app-exclude-test.sh
IMG=ee-php:dev engine/tests/app-owner-test.sh
IMG=ee-php:dev engine/tests/served-readonly-test.sh
IMG=ee-php:dev engine/tests/dropin-test.sh
IMG=ee-php:dev engine/tests/validate.sh
docker run --rm -v "$PWD/engine/difftest:/difftest:ro" ee-php:dev /difftest/cases.sh
docker run --rm -v "$PWD/engine/difftest:/difftest:ro" -v /tmp/z:/results ee-php:dev /difftest/zend-diff.sh
```

`PORT_BASE` (default 18700) and `CNAME_PREFIX` (default `php85-`) choose the
host ports and container names the HTTP tests use.
