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
    out="$(sed -e "s/%%VERSION%%/$version/g" -e "s/%%SUITE%%/$suite/g" Dockerfile.template)"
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
