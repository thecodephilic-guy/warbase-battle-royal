#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
IMAGE=${WARBASE_WEB_IMAGE:-warbase-web:latest}
PACKAGE="$ROOT/warbase-godot/client/candidate-static/candidate-manifest.json"

if [ ! -s "$PACKAGE" ]; then
  echo "Missing packaged frontend assets: $PACKAGE" >&2
  echo "Run: python3 scripts/export_colyseus_web_candidate.py && python3 scripts/package_colyseus_web_candidate.py" >&2
  exit 2
fi

docker build \
  --file "$ROOT/warbase-godot/deploy/Dockerfile.web" \
  --tag "$IMAGE" \
  "$ROOT"
docker image inspect "$IMAGE" --format 'WARBASE_WEB_IMAGE_OK id={{.Id}} size={{.Size}}'
