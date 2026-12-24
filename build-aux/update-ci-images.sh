#!/bin/bash
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
#
# Pin the images in ci-images.json to the digests that Docker Hub has now.
# Prints a line for each image that changed. Needs Docker with buildx, and jq.
set -euo pipefail
cd "$(dirname "$0")"

jq -r '.[].image' ci-images.json | while IFS=@ read -r name old; do
    new=$(docker buildx imagetools inspect "$name" --format '{{.Manifest.Digest}}' < /dev/null)
    if [[ ! $new =~ ^sha256:[0-9a-f]{64}$ ]]; then
        echo "No digest for $name: $new" >&2
        exit 1
    fi
    if [ "$new" != "$old" ]; then
        sed -i "s|$name@$old|$name@$new|" ci-images.json
        echo "- \`$name\`: \`${old:7:12}\` to \`${new:7:12}\`"
    fi
done
