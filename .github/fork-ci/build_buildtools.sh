#!/usr/bin/env bash
# Builds the Deltares buildtools image (Intel oneAPI compilers) locally as localhost/buildtools:local.
# This image is only used inside the job and is never pushed.
set -eo pipefail
# The Deltares Dockerfiles use a BuildKit frontend from the Deltares registry; use the public one.
sed -i 's#^\# syntax=.*#\# syntax=docker/dockerfile:1.4#' ci/dockerfiles/linux/buildtools.Dockerfile ci/dockerfiles/linux/third-party-libs.Dockerfile
docker build . -f ci/dockerfiles/linux/buildtools.Dockerfile -t localhost/buildtools:local \
    --build-arg BASE_IMAGE_URL=almalinux:8 \
    --build-arg INTEL_ONEAPI_VERSION="${INTEL_ONEAPI_VERSION:-2026}"
