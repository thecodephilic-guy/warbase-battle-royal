#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
IMAGE=${WARBASE_BACKEND_IMAGE:-warbase-colyseus:backend}

docker build \
  --file "$ROOT/warbase-colyseus/Dockerfile.backend" \
  --tag "$IMAGE" \
  "$ROOT"
docker image inspect "$IMAGE" --format 'WARBASE_BACKEND_IMAGE_OK id={{.Id}} size={{.Size}}'
