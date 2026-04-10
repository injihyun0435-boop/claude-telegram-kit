---
name: telegram-bg-setup
description: Guides the user through setting up Claude Code as a persistent Telegram-backed background assistant, using the container model from claude-telegram-kit. One bot per container, multiple containers supported, no stuck one-shot dialogs. Use when the user wants to run Claude unattended from Telegram, add a new bot/container to an existing setup, or diagnose why their existing setup is stuck.
---

# telegram-bg-setup

Set up Claude Code to listen on Telegram via the official plugin, using the
`clbg` container model so the session survives detached tmux, multiple
independent bots work, and no first-run dialog ever blocks.

## When to use this skill

Trigger on:
- "set up claude on telegram", "connect claude to telegram"
- "run claude in the background so I can message it"
- "clbg", "claude-bg", "tmux claude setup"
- "add another bot for a separate session"
- "my bg session is stuck / not responding"
- Equivalent phrases in other languages

## Before you start — environment sanity check

Run these and report missing pieces. Don't assume.

```bash
which claude                                  # Claude Code installed?
which bun                                     # plugin dep
which tmux                                    # bg runner dep
python3 --version                             # clbg is Python 3.9+
ls ~/.claude/plugins/cache/claude-plugins-official/telegram/ 2>/dev/null
ls ~/.claude.json 2>/dev/null                 # must exist (claude has been run once)
```

Install missing deps before proceeding:
- Bun: `curl -fsSL https://bun.sh/install | bash`
- tmux: `brew install tmux` (macOS) or distro package manager
- Claude Code: https://claude.com/claude-code

## Step 1 — install claude-telegram-kit

Check if it's already installed (`which clbg`). If not:

```bash
git clone https://github.com/intelli-bruce/claude-telegram-kit.git ~/claude-telegram-kit
ln -s ~/claude-telegram-kit/scripts/claude-bg.sh ~/.local/bin/clbg
chmod +x ~/.local/bin/clbg
```

Verify: `clbg --help` should print the subcommand list.

## Step 2 — install the Telegram plugin (once per machine)

If `~/.claude/plugins/cache/claude-plugins-official/telegram/` doesn't exist:

Tell the user to run these inside a Claude Code session:
```
/plugin install telegram@claude-plugins-official
/reload-plugins
```
Then `/quit`.

## Step 3 — apply the typing indicator patch (recommended, once per machine)

```bash
PLUGIN_DIR="$HOME/.claude/plugins/cache/claude-plugins-official/telegram/0.0.4"
if ! grep -q "LOCAL PATCH" "$PLUGIN_DIR/server.ts"; then
  cp "$PLUGIN_DIR/server.ts" "$PLUGIN_DIR/server.ts.orig"
  patch -d "$PLUGIN_DIR" -p1 < ~/claude-telegram-kit/patches/telegram-typing-indicator.patch
  echo "patched"
else
  echo "patch already applied"
fi
```

Warn the user that plugin upgrades will wipe this patch. Re-apply from
`server.ts.orig` after upgrades.

## Step 4 — create a Telegram bot

The user does this interactively. Give them exact instructions:

> Open [@BotFather](https://t.me/BotFather) in Telegram and send `/newbot`.
>
> It asks for:
> 1. A **name** (shown in chat headers, can contain spaces)
> 2. A **username** ending in `bot` (e.g. `my_assistant_bot`)
>
> It replies with a token that looks like `123456789:AAH...`. Copy it.

**If the user pastes BotFather output directly**, extract the token
(matches `\d+:AA[A-Za-z0-9_-]+`) and proceed without asking questions.

## Step 5 — create the container (one command)

Pick a label (alphanumeric + underscore/dash). Ask the user if they don't
have one in mind. Suggest `main` for the first, `work`/`personal`/`test`
for subsequent.

### Path A: user's Telegram ID is known

If you know the user's Telegram user ID (from an existing container's
`access.json`, or they told you), use `--allow` to skip pairing entirely:

```bash
clbg new <label> --token <token> --allow <telegram_user_id>
```

This does everything in one shot:
1. Creates `~/.claude-bg/<label>/` with CLAUDE.md + memory/
2. Creates `~/.claude/channels/telegram-<label>/` with `.env` and `access.json`
3. Links the bot token and verifies via Telegram `getMe`
4. Pre-populates the allowlist (security boundary — see `docs/SECURITY.md`)
5. Pre-injects trust into `~/.claude.json` (prevents first-run dialogs)
6. Auto-starts in detached tmux with auto-restart wrapper

**Done.** Skip to Step 6 (test).

### Path B: user's Telegram ID is unknown — use pairing

```bash
clbg new <label> --token <token>
```

This creates the container and starts it in **pairing mode**. Tell the
user: "DM your new bot now. It'll reply with a 6-character pairing code."

Once they give you the code:
```bash
clbg approve <label> <code>
```

This approves the user, adds them to the allowlist, and switches to
allowlist mode. The bot responds immediately — no restart needed.

### Optional flags

- `--persona coder|researcher|default` — CLAUDE.md template
- `--claude-md <path>` — custom CLAUDE.md template
- `--notes "description"` — free-form description

### Security note

**The allowlist is not optional.** The container runs with
`--dangerously-skip-permissions`, which means every shell command gets
auto-approved. The allowlist is the only thing stopping an unauthorized
Telegram user from running arbitrary code. See `docs/SECURITY.md`.

## Step 6 — test

Ask the user to DM their bot. Tell them to look for:
1. 👀 reaction on their message (within a second or two)
2. "typing…" in the chat header, held until reply
3. The reply

If any are missing, hand off to `docs/TROUBLESHOOTING.md` — don't
improvise. Every failure mode you're likely to see is already documented.

## Common diagnostic one-liners

Report which containers exist and their status:
```bash
clbg list
```

Deep status for one container (last session id, cost, token usage,
sessions-index if available):
```bash
clbg status <label>
```

Is the bg session stuck? Check its tmux screen:
```bash
tmux capture-pane -t claude-bg-<label>:0 -p | tail -30
```

Did the plugin actually register with Claude Code? Check the MCP log for
`Channel notifications registered` (good) or `Channel notifications skipped`
(bad — flag was missing):
```bash
ls -t ~/Library/Caches/claude-cli-nodejs/-Users-*--claude-bg-<label>/mcp-logs-plugin-telegram-telegram/*.jsonl \
  | head -1 | xargs tail
```

Is the bun MCP server actually running and connected to Telegram?
```bash
pgrep -f "bun server.ts"
lsof -a -p $(pgrep -f 'bun server.ts' | head -1) -i | grep 149.154
```

## Reporting back

When done, report:
- Which containers exist (`clbg list` output, redact cost if sensitive)
- Whether the typing patch was applied
- Whether allowlist is populated (count only, not the IDs)
- The attach command for each container (`clbg attach <label>`)
- The restart command (`clbg restart <label>`)

Do NOT:
- Paste bot tokens into chat
- Paste `access.json` contents with real user IDs
- Kill existing tmux sessions without confirmation
- Modify `~/.claude.json` directly — use `clbg new` which does it safely
  with a backup
