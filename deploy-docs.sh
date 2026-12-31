#!/usr/bin/env bash
# Deploy documentation to GitHub Pages
#
# Usage:
#   ./deploy-docs.sh
#
# Requirements:
#   - Node.js >= 18
#   - npm install completed
#   - Git repository with GitHub Pages enabled

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCS_DIR="$ROOT/docs/.vitepress/dist"

say() { printf '\033[36m[deploy]\033[0m %s\n' "$*"; }
fail() { printf '\033[31m[deploy]\033[0m %s\n' "$*" >&2; exit 1; }

# Check prerequisites
say "Checking prerequisites..."
command -v node >/dev/null 2>&1 || fail "Node.js not found"
command -v npm >/dev/null 2>&1 || fail "npm not found"

NODE_VERSION=$(node --version | cut -d'v' -f2 | cut -d'.' -f1)
if [ "$NODE_VERSION" -lt 18 ]; then
  fail "Node.js version >= 18 required (current: $(node --version))"
fi

say "✓ Prerequisites OK"

# Install dependencies
if [ ! -d "$ROOT/node_modules" ]; then
  say "Installing dependencies..."
  cd "$ROOT"
  npm install || fail "npm install failed"
fi

# Build documentation
say "Building documentation..."
cd "$ROOT"
npm run docs:build || fail "Build failed"

if [ ! -d "$DOCS_DIR" ]; then
  fail "Build output not found at $DOCS_DIR"
fi

say "✓ Build complete"

# Deploy to GitHub Pages
say "Deploying to GitHub Pages..."

# Check if gh-pages is installed
if ! npm list gh-pages >/dev/null 2>&1; then
  say "Installing gh-pages..."
  npm install -D gh-pages || fail "Failed to install gh-pages"
fi

# Deploy
npx gh-pages -d "$DOCS_DIR" \
  --dotfiles \
  --message "Deploy documentation to GitHub Pages" \
  || fail "Deployment failed"

say "✓ Deployment complete"
say ""
say "Documentation deployed to GitHub Pages!"
say "Visit: https://mizuka-wu.github.io/laya-mlx-desktop/"