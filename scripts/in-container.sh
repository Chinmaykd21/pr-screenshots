#!/usr/bin/env bash
# Runs inside the Playwright image. Called by shoot.sh; not meant to be run by hand.
set -euo pipefail

# Playwright library matching the image's browsers, cached between runs.
if [ ! -f "/cache/pw-$PW_VERSION/node_modules/playwright/package.json" ]; then
  mkdir -p "/cache/pw-$PW_VERSION"
  npm install --prefix "/cache/pw-$PW_VERSION" --no-audit --no-fund --cache /cache/npm "playwright@$PW_VERSION" > /out/playwright-install.log 2>&1
fi
export OUT_DIR=/out PW_SEARCH="/cache/pw-$PW_VERSION"
export npm_config_cache=/cache/npm YARN_CACHE_FOLDER=/cache/yarn npm_config_store_dir=/cache/pnpm-store BUN_INSTALL_CACHE_DIR=/cache/bun-cache

if [ "$MODE" = links ]; then
  # A localhost link means the caller's machine. Forward the same port inside the container to it,
  # so the browser still asks for "localhost": dev servers such as Vite refuse other host names.
  for url in "$BEFORE_URL" "$AFTER_URL"; do
    port="$(printf '%s' "$url" | sed -nE 's#^(https?)://(localhost|127\.0\.0\.1)(:([0-9]+))?([/?#].*)?$#\1 \4#p')"
    [ -n "$port" ] || continue
    set -- $port; p="${2:-}"; [ -n "$p" ] || { [ "$1" = https ] && p=443 || p=80; }
    node -e '
      const net = require("net"), p = +process.argv[1];
      net.createServer(c => { const s = net.connect(p, "host.docker.internal"); c.pipe(s).pipe(c);
        c.on("error", () => s.destroy()); s.on("error", () => c.destroy()); }).listen(p).on("error", () => {});
    ' "$p" &
  done
  sleep 1
  [ -n "$BEFORE_URL" ] && node /out/capture.cjs before "$BEFORE_URL"
  node /out/capture.cjs after "$AFTER_URL"
  node /out/summary.cjs
  exit 0
fi

# Start mode: code at the fork point arrives as a tar on stdin.
mkdir -p /app && cd /app && tar -x
corepack enable > /dev/null 2>&1 || true
if [ "$(bash /out/run.sh --detect /app)" = bun ] && ! command -v bun > /dev/null; then
  # The image has no bun: fetch the version the project names (else the latest) into the cache.
  v="$(sed -nE 's/.*"packageManager"[[:space:]]*:[[:space:]]*"bun@([^"+]+).*/\1/p' package.json | head -1)"
  v="${v:-latest}"
  [ -x "/cache/bun-$v/node_modules/.bin/bun" ] || npm install --prefix "/cache/bun-$v" --no-audit --no-fund "bun@$v" > /out/bun-install.log 2>&1
  export PATH="/cache/bun-$v/node_modules/.bin:$PATH"
fi
APP_DIR=/app HEAD_ARCHIVE="${HEAD_ARCHIVE:-/out/head.tar}" exec bash /out/run.sh
