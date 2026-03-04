#!/usr/bin/env bash
# setup-hooks.sh — Run this after cloning to activate Git hooks
# This tells Git to use the .githooks/ directory instead of the default .git/hooks/

set -e

echo "🔧 Setting up Git hooks..."

git config core.hooksPath .githooks
chmod +x .githooks/pre-commit
chmod +x .githooks/commit-msg
chmod +x .githooks/pre-push

echo "✅ Hooks activated! The following hooks are now enforced:"
echo "   - pre-commit:  blocks secrets, forbidden files, large files"
echo "   - commit-msg:  enforces conventional commit format"
echo "   - pre-push:    blocks direct pushes to main/master/production"
echo ""
echo "🚨 Remember: never use --no-verify to bypass these hooks."
