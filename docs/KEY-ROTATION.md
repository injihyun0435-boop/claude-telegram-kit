# Multi-Account Key Rotation

Share Claude Code usage limits across multiple Claude Max accounts.
When one account hits its daily or monthly cap, the next session
automatically falls over to the next account.

## How it works

Claude Code's `apiKeyHelper` setting lets you provide a script that returns
an authentication token at startup. This kit supplies a script
(`key-rotator.sh`) that:

1. Reads setup-tokens from `~/.claude/api-keys.txt`
2. Health-checks the current token against the Anthropic API
3. If it's rate-limited (429) or expired (401), moves to the next token
4. Returns the first token that passes

**About setup-tokens.** `claude setup-token` generates a long-lived
OAuth token (1 year) tied to your Claude Max/Pro subscription. Unlike
Anthropic Console API keys (pay-per-use), setup-tokens consume your
subscription quota — no separate billing.

**Why `anthropic-beta: oauth-2025-04-20`?** The standard Anthropic API
doesn't accept OAuth tokens on `/v1/messages` without this beta flag.
Claude Code adds it automatically; the health check in `key-rotator.sh`
includes it explicitly so the test matches real behavior.

---

## Install

```bash
bash scripts/install-key-rotation.sh
```

This copies `key-rotator.sh` to `~/.claude/`, adds `apiKeyHelper` to your
`settings.json`, and creates an empty `~/.claude/api-keys.txt` template.

---

## Generate setup-tokens

Each account needs its own setup-token. Run this for each account:

```bash
claude setup-token
```

A browser window opens. Log in with the account. After completing the flow,
a token (`sk-ant-oat01-...`) is displayed — copy it.

For the second account:

```bash
claude auth logout
claude setup-token   # login with account 2, copy the new token
```

Add each token to `~/.claude/api-keys.txt`:

```
# Account 1 (Claude Max — bruce@example.com)
sk-ant-oat01-Em4C...

# Account 2 (Claude Max — dev@example.com)
sk-ant-oat01-xyQb...
```

Tokens are tried in order. When account 1 is exhausted, account 2 is used
automatically on the next session start.

---

## Verify the setup

```bash
~/.claude/key-rotator.sh --status
```

Example output:

```
tokens: 2  active: 1

  [1] sk-ant-oat01-Em4C... ← active  ✓ OK
  [2] sk-ant-oat01-xyQb...           ✗ FAIL (rate-limited or expired)
```

A ✗ FAIL on account 2 means it's rate-limited — rotation will skip it and
return to it once the limit resets.

---

## Manual commands

```bash
# Force rotate to next account (skip health check)
~/.claude/key-rotator.sh --next

# Pin a specific account by index
~/.claude/key-rotator.sh --set 2

# Check all tokens
~/.claude/key-rotator.sh --status
```

---

## Important: remove ANTHROPIC_API_KEY from your shell

Claude Code checks `ANTHROPIC_API_KEY` environment variable before
`apiKeyHelper`. If it's set in your `.zshrc` or `.bashrc`, it will always
override the rotator — the rotator will never run.

Check for it:

```bash
grep -r ANTHROPIC_API_KEY ~/.zshrc ~/.bashrc ~/.zprofile 2>/dev/null
```

If found, remove the export lines. Open a new terminal after removing them.

---

## Troubleshooting

**"error: no tokens found in api-keys.txt"**
The file exists but has no uncommented `sk-ant-oat01-...` lines.
Check for leading `# ` on the token lines.

**All tokens ✗ FAIL**
All accounts have hit their limits simultaneously. The rotator returns
the first token and Claude Code shows the rate-limit error. Wait for
the earliest-resetting account and try again.

**Token shows ✓ OK in --status but Claude Code still fails**
The health check consumes one haiku token. If the account has exactly
zero tokens left after the check, the next real request can still fail.
This is rare and self-correcting on the next session start.

**"apiKeyHelper failed" in Claude Code**
The script exited with an error. Check the log:

```bash
tail -20 ~/.claude/.key-rotator.log
```

---

## Rotation log

Every health check and rotation is logged to `~/.claude/.key-rotator.log`:

```
2026-04-10 08:19:43 health check: sk-ant-oat01-Em4C... → HTTP 429
2026-04-10 08:19:47 health check: sk-ant-oat01-xyQb... → HTTP 200
2026-04-10 08:19:47 rotated: key[1] → key[2]
```
