#!/usr/bin/env bash
# Pushes an image to GHCR, retrying a few times. The first push to a new GHCR package with the
# workflow token is sometimes denied even though the package is created; the next push succeeds.
set -uo pipefail
image=$1
for attempt in 1 2 3; do
    if docker push "$image"; then
        exit 0
    fi
    echo "Push attempt $attempt of $image failed; retrying in 20 s"
    sleep 20
done
exit 1
