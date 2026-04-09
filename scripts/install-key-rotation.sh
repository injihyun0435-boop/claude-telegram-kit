#!/usr/bin/env bash
# install-key-rotation.sh — set up multi-account Claude Code key rotation.
#
# What this does:
#   1. Copies key-rotator.sh to ~/.claude/
#   2. Adds "apiKeyHelper" to your Claude Code settings.json
#   3. Creates ~/.claude/api-keys.txt (if it doesn't exist)
#   4. Guides you through generating setup-tokens
#
# Usage:
#   bash scripts/install-key-rotation.sh
#
# Requirements:
#   - Claude Code CLI installed (claude command available)
#   - Claude Max or Pro subscription
#   - curl, python3

set -euo pipefail

CLAUDE_DIR="${HOME}/.claude"
KEYS_FILE="${CLAUDE_DIR}/api-keys.txt"
ROTATOR_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/key-rotator.sh"
ROTATOR_DEST="${CLAUDE_DIR}/key-rotator.sh"

# Find settings.json (user-level Claude Code settings)
find_settings() {
  # Claude Code reads settings from these locations in order
  local candidates=(
    "${HOME}/dotfiles/claude/settings.json"
    "${HOME}/.claude/settings.json"
  )
  for f in "${candidates[@]}"; do
    if [[ -f "$f" ]]; then
      echo "$f"; return
    fi
  done
  # Fallback: create it
  echo "${CLAUDE_DIR}/settings.json"
}

echo "=== Claude Code key rotation installer ==="
echo ""

# --- 1. Copy key-rotator.sh ---
echo "[1/4] Installing key-rotator.sh..."
if [[ ! -f "$ROTATOR_SRC" ]]; then
  echo "ERROR: key-rotator.sh not found at $ROTATOR_SRC" >&2
  echo "       Run this script from the claude-telegram-kit repo root." >&2
  exit 1
fi
cp "$ROTATOR_SRC" "$ROTATOR_DEST"
chmod +x "$ROTATOR_DEST"
echo "      → $ROTATOR_DEST"

# --- 2. Update settings.json ---
SETTINGS_FILE=$(find_settings)
echo "[2/4] Updating settings.json ($SETTINGS_FILE)..."

if [[ ! -f "$SETTINGS_FILE" ]]; then
  echo '{"apiKeyHelper": "~/.claude/key-rotator.sh"}' > "$SETTINGS_FILE"
  echo "      → created with apiKeyHelper"
elif python3 -c "import json,sys; d=json.load(open('$SETTINGS_FILE')); sys.exit(0 if 'apiKeyHelper' in d else 1)" 2>/dev/null; then
  echo "      → apiKeyHelper already set, skipping"
else
  python3 - "$SETTINGS_FILE" <<'PYEOF'
import json, sys
path = sys.argv[1]
with open(path) as f:
    d = json.load(f)
d["apiKeyHelper"] = "~/.claude/key-rotator.sh"
with open(path, "w") as f:
    json.dump(d, f, indent=2)
print(f"      → added apiKeyHelper to {path}")
PYEOF
fi

# --- 3. Create api-keys.txt if missing ---
echo "[3/4] Checking api-keys.txt..."
if [[ -f "$KEYS_FILE" ]]; then
  TOKEN_COUNT=$(grep -cE '^sk-ant-' "$KEYS_FILE" 2>/dev/null || echo 0)
  echo "      → exists ($TOKEN_COUNT token(s) registered)"
else
  cat > "$KEYS_FILE" <<'EOF'
# Claude Code Setup Tokens — multi-account rotation
# One setup-token per line. Generated via `claude setup-token`.
# key-rotator.sh health-checks each token and rotates when an account hits its limit.

# Account 1 — paste your token below (remove the # prefix)
# sk-ant-oat01-...
EOF
  echo "      → created empty template at $KEYS_FILE"
fi

# --- 4. Guide through token generation ---
echo "[4/4] Setup tokens..."
echo ""

TOKEN_COUNT=$(grep -cE '^sk-ant-' "$KEYS_FILE" 2>/dev/null || echo 0)

if (( TOKEN_COUNT == 0 )); then
  echo "  No tokens registered yet. Run this to generate one:"
  echo ""
  echo "    claude setup-token"
  echo ""
  echo "  This opens a browser login. After completing it, a token like"
  echo "  sk-ant-oat01-... is displayed. Add it to:"
  echo ""
  echo "    $KEYS_FILE"
  echo ""
  echo "  For multiple accounts (rotation), repeat with each account:"
  echo "    claude auth logout"
  echo "    claude setup-token   # login with account 2"
  echo "    # paste the new token into api-keys.txt"
else
  echo "  $TOKEN_COUNT token(s) found."
  echo ""
  echo "  Run ~/.claude/key-rotator.sh --status to verify:"
fi

echo ""
echo "=== Done ==="
echo ""
echo "Quick commands:"
echo "  ~/.claude/key-rotator.sh --status   # check all tokens"
echo "  ~/.claude/key-rotator.sh --next     # force rotate to next account"
echo ""
echo "NOTE: If you have ANTHROPIC_API_KEY in your shell environment (.zshrc/"
echo ".bashrc), remove it — the env var overrides apiKeyHelper."
echo "Look for lines like:  export ANTHROPIC_API_KEY=..."
