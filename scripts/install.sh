#!/usr/bin/env bash
# install.sh — put `codex-review` on PATH and check the setup. Safe to re-run.
# It changes nothing except the symlink; it prints the settings to add.
#
# Usage: scripts/install.sh [BIN_DIR]     (default: ~/.local/bin)

set -uo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT="$(dirname "$SELF")/codex-review.sh"
BIN="${1:-$HOME/.local/bin}"

ok()   { echo "  ok    $*"; }
warn() { echo "  WARN  $*"; }
info() { echo "  --    $*"; }

echo "codex-reviewers setup"
echo

echo "1. codex-review on PATH"
mkdir -p "$BIN"
chmod +x "$SCRIPT"
ln -sfn "$SCRIPT" "$BIN/codex-review" && ok "$BIN/codex-review -> $SCRIPT"
case ":$PATH:" in
  *":$BIN:"*) ok "$BIN is on PATH" ;;
  *) warn "$BIN is not on PATH. Add this to ~/.bashrc or ~/.zshrc, then open a new shell:"
     echo "          export PATH=\"$BIN:\$PATH\"" ;;
esac
info "Re-run this script after a plugin update: the installed path includes the version."
echo

echo "2. Tools"
if command -v codex >/dev/null 2>&1; then
  ok "codex found at $(command -v codex) ($(codex --version 2>/dev/null))"
  if codex login status >/dev/null 2>&1; then ok "codex is signed in"
  else warn "codex login status failed: run \`codex login\` once."; fi
else
  warn "codex not found. Install: npm install -g @openai/codex (or brew install codex), then codex login"
fi
command -v jq >/dev/null 2>&1 && ok "jq" || warn "jq missing: brew install jq / apt install jq"
command -v git >/dev/null 2>&1 && ok "git" || warn "git missing"
echo

cat <<'EOF2'
3. Settings to add yourself in Claude Code, ~/.claude/settings.json (merge with what is there):
     { "permissions": { "allow": ["Bash(codex-review *)"] },
       "sandbox": { "excludedCommands": ["codex-review *"] } }
   The sandbox entry is needed only with Claude Code sandboxing on: Codex calls OpenAI's servers.

4. Optional project review rules: ~/.config/codex-reviewers/<repo folder name>.md
   (for example "design docs stay high level; dev tools: normal use only"). They are never read
   from the checkout under review.
EOF2
