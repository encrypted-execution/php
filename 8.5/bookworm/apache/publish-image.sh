#!/bin/bash
# Copyright (c) 2020 Polyverse Corporation
# Publish script for PHP 8.5 Apache on Debian Bookworm

set -e

image="ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian"

echo "$(date) Obtaining current git sha for tagging the docker image"
if [[ "$headsha" == "" ]]; then
	headsha=$(git rev-parse --verify HEAD)
fi

echo "Building image: $image:$headsha"
docker build -t $image:$headsha -f Dockerfile ../../..

docker tag $image:$headsha $image:latest

if [[ "$1" == "-g" ]] || [[ "$1" == "-p" ]]; then
	echo "Pushing to Github Container Repository"
	docker push $image:$headsha
	docker push $image:latest
	echo "Successfully pushed:"
	echo "  - $image:$headsha"
	echo "  - $image:latest"
else
	echo "Image built successfully (not pushed)"
	echo "To push, run with -g or -p flag"
fi
