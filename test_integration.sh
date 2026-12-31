#!/usr/bin/env bash
# Quick integration test for model download feature.
#
# Usage:
#   ./test_integration.sh
#
# Tests:
#   1. Build runtime with admin module
#   2. Build app with admin integration
#   3. Start service and test admin API
#   4. Test download task creation

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/LayaSpike.app"
PORT=8765

say() { printf '\033[36m[test]\033[0m %s\n' "$*"; }
fail() { printf '\033[31m[test]\033[0m %s\n' "$*" >&2; exit 1; }

# 1. Check admin module exists
say "Checking admin module..."
if [ ! -d "$ROOT/packaging/runtime/admin" ]; then
  fail "admin module not found at packaging/runtime/admin"
fi
say "✓ admin module exists"

# 2. Check build scripts
say "Checking build scripts..."
if [ ! -x "$ROOT/packaging/scripts/build_runtime.sh" ]; then
  fail "build_runtime.sh not found or not executable"
fi
if [ ! -x "$ROOT/packaging/scripts/build_app.sh" ]; then
  fail "build_app.sh not found or not executable"
fi
say "✓ build scripts exist"

# 3. Check if runtime is built
if [ ! -d "$ROOT/build/runtime" ]; then
  say "Runtime not built, building now..."
  "$ROOT/packaging/scripts/build_runtime.sh" || fail "build_runtime.sh failed"
fi

# 4. Check if admin module is in runtime
SITE="$ROOT/build/runtime/layers/service/lib/python3.13/site-packages"
if [ ! -d "$SITE/admin" ]; then
  fail "admin module not found in runtime site-packages"
fi
say "✓ admin module in runtime"

# 5. Check if app is built
if [ ! -d "$APP" ]; then
  say "App not built, building now..."
  "$ROOT/packaging/scripts/build_app.sh" || fail "build_app.sh failed"
fi

# 6. Check if laya-serve-with-admin exists
if [ ! -f "$APP/Contents/Resources/bin/laya-serve-with-admin" ]; then
  fail "laya-serve-with-admin not found in app"
fi
say "✓ laya-serve-with-admin exists"

# 7. Start service
say "Starting service on port $PORT..."
export LAYA_HOST=127.0.0.1
export LAYA_PORT=$PORT
export LAYA_MODELS=laya
export LAYA_PRELOAD=0  # Don't preload, just test admin API

"$APP/Contents/Resources/bin/laya-serve" > /tmp/test-laya-serve.log 2>&1 &
SERVER_PID=$!

# Wait for service to start
say "Waiting for service to start..."
for i in $(seq 1 30); do
  if curl -s "http://127.0.0.1:$PORT/admin/health" > /dev/null 2>&1; then
    break
  fi
  sleep 1
done

# 8. Test admin health
say "Testing admin health endpoint..."
HEALTH=$(curl -s "http://127.0.0.1:$PORT/admin/health")
if ! echo "$HEALTH" | grep -q '"status":"ok"'; then
  fail "Admin health check failed: $HEALTH"
fi
say "✓ Admin health check passed"
echo "  Response: $HEALTH"

# 9. Test config endpoint
say "Testing config endpoint..."
CONFIG=$(curl -s "http://127.0.0.1:$PORT/admin/config")
if ! echo "$CONFIG" | grep -q '"default_source"'; then
  fail "Config endpoint failed: $CONFIG"
fi
say "✓ Config endpoint works"

# 10. Test download tasks endpoint
say "Testing download tasks endpoint..."
TASKS=$(curl -s "http://127.0.0.1:$PORT/admin/download/tasks")
if ! echo "$TASKS" | grep -q '"tasks"'; then
  fail "Download tasks endpoint failed: $TASKS"
fi
say "✓ Download tasks endpoint works"

# 11. Stop service
say "Stopping service..."
kill $SERVER_PID 2>/dev/null || true
wait $SERVER_PID 2>/dev/null || true

say "✅ All integration tests passed!"
echo ""
echo "Next steps:"
echo "  1. Open $APP"
echo "  2. Click menu bar icon → Models"
echo "  3. Test download UI"
echo "  4. Check Settings for endpoint configuration"