#!/usr/bin/env bash
# Generate every <version>/<suite>/apache/Dockerfile from Dockerfile.template
# (same idea as upstream docker-library/php). The variants are the existing
# directories; to add one: mkdir -p 8.6/trixie/apache && ./apply-templates.sh
#
#   ./apply-templates.sh          regenerate
#   ./apply-templates.sh --check  exit 1 if any generated file is out of date
set -euo pipefail
cd "$(dirname "$0")"
check=0; [ "${1:-}" = --check ] && check=1
rc=0
for dir in [0-9]*/*/apache; do
    [ -d "$dir" ] || continue
    IFS=/ read -r version suite _ <<<"$dir"
    # Official multi-architecture index digests, resolved with:
    #   docker buildx imagetools inspect "php:$version-apache-$suite" \
    #     --format '{{json .Manifest}}' | jq -r .digest
    # Review upstream and update the relevant entry deliberately; never replace
    # these with a floating tag. See CONTRIBUTING.md for controlled overrides.
    case "$version/$suite" in
        8.5/trixie) base_digest=sha256:482f5e761acf3dae9115046094165205ec33f6492de9d0f1fc714a634f2b2d5e;;
        8.5/bookworm) base_digest=sha256:064db5d626d35853eb910647cc0dfd9baa94ea19420afab8664d7951711ab877;;
        *) echo "no reviewed PHP_BASE digest for $version/$suite; add one to apply-templates.sh" >&2; exit 1;;
    esac
    out="$(sed -e "s/%%VERSION%%/$version/g" -e "s/%%SUITE%%/$suite/g" -e "s/%%PHP_BASE_DIGEST%%/$base_digest/g" Dockerfile.template)"
    if [ "$check" = 1 ]; then
        if [ "$out" != "$(cat "$dir/Dockerfile" 2>/dev/null)" ]; then
            echo "$dir/Dockerfile is out of date: run ./apply-templates.sh" >&2; rc=1
        fi
    else
        printf '%s\n' "$out" > "$dir/Dockerfile"
        echo "generated $dir/Dockerfile"
    fi
done
exit $rc
