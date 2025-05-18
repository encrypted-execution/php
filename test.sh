#!/bin/bash

set -ex

cd encrypted-execution
./publish-image.sh

cd ../8.4/bookworm/apache
./publish-image.sh

image="ghcr.io/encrypted-execution/encrypted-php8.4-apache-debian"

echo "$(date) Obtaining current git sha for tagging the docker image"
headsha=$(git rev-parse --verify HEAD)

cd ../../..
docker run --rm -it -v $PWD/ee:/ee $image:$headsha bash
