#!/usr/bin/env zsh
# key-rotator.sh — Claude Code apiKeyHelper for multi-account setup-token rotation.
#
# Claude Code calls this script when it needs an authentication token.
# Setup-tokens (sk-ant-oat01-...) are long-lived OAuth tokens from `claude setup-token`,
# tied to Claude Max/Pro subscription limits.
#
# On each invocation, this script:
# 1. Reads tokens from api-keys.txt (one per line, comments/blanks ignored)
# 2. Tests the current token against Anthropic API with Bearer + oauth beta
# 3. If the token is rate-limited (429) or invalid (401), tries the next one
# 4. Returns the first working token
#
# Manual commands:
#   --next         Advance to next token without health check
#   --set <n>      Pin active token index (1-based)
#   --status       Show current state and token validity
#
# Install:
#   scripts/install-key-rotation.sh
#
# File format for api-keys.txt: one token per line, blank lines and #comments ignored.
# Example:
#   # Account 1 (Claude Max)
#   sk-ant-oat01-Em4C...
#   # Account 2 (Claude Max)
#   sk-ant-oat01-xyQb...

set -euo pipefail

KEYS_FILE="${HOME}/.claude/api-keys.txt"
STATE_FILE="${HOME}/.claude/.key-rotator-state"
LOG_FILE="${HOME}/.claude/.key-rotator.log"
HEALTH_CHECK_TIMEOUT=5  # seconds

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG_FILE" 2>/dev/null || true
}

# Read tokens (skip blank lines and comments)
if [[ ! -f "$KEYS_FILE" ]]; then
  echo "error: $KEYS_FILE not found — run scripts/install-key-rotation.sh" >&2
  exit 1
fi

KEYS=()
while IFS= read -r line; do
  [[ "$line" =~ ^[[:space:]]*# ]] && continue
  [[ -z "${line// /}" ]] && continue
  KEYS+=("$line")
done < "$KEYS_FILE"

NUM_KEYS=${#KEYS[@]}

if (( NUM_KEYS == 0 )); then
  echo "error: no tokens found in $KEYS_FILE" >&2
  exit 1
fi

# Read current state (1-based index)
read_index() {
  local idx=1
  if [[ -f "$STATE_FILE" ]]; then
    local saved
    saved=$(<"$STATE_FILE" 2>/dev/null || echo "1")
    if [[ "$saved" =~ ^[0-9]+$ ]] && (( saved >= 1 && saved <= NUM_KEYS )); then
      idx=$saved
    fi
  fi
  echo "$idx"
}

# Health check: test token against /v1/messages (minimal request, Bearer + oauth beta).
# Returns 0 (success) if token is usable, 1 if rate-limited or invalid.
#
# Why /v1/messages and not /v1/models?
# /v1/models returns 200 even when the account's inference limit is exhausted,
# so it can't detect a full account. A 1-token haiku request catches the real limit.
check_token() {
  local token="$1"
  local http_code
  http_code=$(curl -sS -o /dev/null -w '%{http_code}' \
    --max-time "$HEALTH_CHECK_TIMEOUT" \
    -X POST https://api.anthropic.com/v1/messages \
    -H "Authorization: Bearer ${token}" \
    -H "anthropic-version: 2023-06-01" \
    -H "anthropic-beta: oauth-2025-04-20" \
    -H "content-type: application/json" \
    -d '{"model":"claude-haiku-4-5-20251001","max_tokens":1,"messages":[{"role":"user","content":"x"}]}' \
    2>/dev/null) || http_code="000"

  log "health check: ${token:0:20}... → HTTP $http_code"

  case "$http_code" in
    2*) return 0 ;;  # working
    *)  return 1 ;;  # 401=expired, 429=rate-limited, 000=network error
  esac
}

# --- Handle explicit commands ---
if (( $# > 0 )); then
  case "$1" in
    --next)
      CURRENT_INDEX=$(read_index)
      NEXT_INDEX=$(( (CURRENT_INDEX % NUM_KEYS) + 1 ))
      echo "$NEXT_INDEX" > "$STATE_FILE"
      log "manual rotate: key[$CURRENT_INDEX] → key[$NEXT_INDEX]"
      echo "${KEYS[$NEXT_INDEX]}"
      exit 0
      ;;
    --set)
      if (( $# < 2 )) || [[ ! "$2" =~ ^[0-9]+$ ]]; then
        echo "error: usage: $0 --set <index>" >&2; exit 1
      fi
      if (( $2 < 1 || $2 > NUM_KEYS )); then
        echo "error: index must be 1–$NUM_KEYS" >&2; exit 1
      fi
      echo "$2" > "$STATE_FILE"
      log "manual set: key[$2]"
      echo "${KEYS[$2]}"
      exit 0
      ;;
    --status)
      CURRENT_INDEX=$(read_index)
      echo "tokens: $NUM_KEYS  active: $CURRENT_INDEX"
      echo ""
      for i in $(seq 1 $NUM_KEYS); do
        local_marker=""
        (( i == CURRENT_INDEX )) && local_marker=" ← active"
        printf "  [%d] %s...%s " "$i" "${KEYS[$i]:0:20}" "$local_marker"
        if check_token "${KEYS[$i]}"; then
          echo "✓ OK"
        else
          echo "✗ FAIL (rate-limited or expired)"
        fi
      done
      exit 0
      ;;
    *)
      echo "error: unknown argument '$1'" >&2
      echo "usage: $0 [--next | --set <n> | --status]" >&2
      exit 1
      ;;
  esac
fi

# --- Default: return a working token ---

# Single token: skip health check (no point spending the request)
if (( NUM_KEYS == 1 )); then
  log "single token — returning key[1] without health check"
  echo "${KEYS[1]}"
  exit 0
fi

CURRENT_INDEX=$(read_index)

# Try from current index, wrapping around
for (( attempt=0; attempt < NUM_KEYS; attempt++ )); do
  TRY_INDEX=$(( ((CURRENT_INDEX - 1 + attempt) % NUM_KEYS) + 1 ))

  if check_token "${KEYS[$TRY_INDEX]}"; then
    if (( TRY_INDEX != CURRENT_INDEX )); then
      log "rotated: key[$CURRENT_INDEX] → key[$TRY_INDEX]"
      echo "$TRY_INDEX" > "$STATE_FILE"
    else
      log "key[$TRY_INDEX] OK"
    fi
    echo "${KEYS[$TRY_INDEX]}"
    exit 0
  fi
done

# All tokens failed — return current, let Claude Code surface the error
log "WARNING: all $NUM_KEYS tokens failed — returning key[$CURRENT_INDEX]"
echo "${KEYS[$CURRENT_INDEX]}"
