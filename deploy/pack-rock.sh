#!/usr/bin/env bash
# Builds a binary (all-arch, pure Lua) .rock for ai-jev-guard inside kong:3.9.
# Usage (from repo root): deploy/pack-rock.sh [output_dir]   (default: dist/)
# Output: <output_dir>/kong-plugin-ai-jev-guard-0.1.0-1.all.rock
set -euo pipefail
OUT=${1:-dist}
KONG_IMAGE=${KONG_IMAGE:-kong:3.9}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
ROOT=$(cd "$(dirname "$0")/.." && pwd)

# `luarocks pack` needs `zip`, which kong:3.9 does not ship; install it in a
# throwaway container. The rockspec is built from the local tree with
# `luarocks make`, so the git source URL in the rockspec is never fetched.
docker run --rm -u root \
  -v "$ROOT/kong-plugin-ai-jev-guard-0.1.0-1.rockspec:/src/kong-plugin-ai-jev-guard-0.1.0-1.rockspec:ro" \
  -v "$ROOT/kong/plugins/ai-jev-guard:/src/kong/plugins/ai-jev-guard:ro" \
  -v "$OUT:/out" -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  --entrypoint sh "$KONG_IMAGE" -ec '
    apt-get update -qq >/dev/null && apt-get install -y -qq zip >/dev/null
    cp -r /src /build && cd /build
    luarocks make kong-plugin-ai-jev-guard-0.1.0-1.rockspec >/dev/null
    cd /out && luarocks pack kong-plugin-ai-jev-guard 0.1.0-1
    chown "$HOST_UID:$HOST_GID" /out/*.rock'
ls -l "$OUT"/kong-plugin-ai-jev-guard-0.1.0-1.all.rock
