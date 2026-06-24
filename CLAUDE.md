# CLAUDE.md

Guidance for AI assistants (Claude Code and others) working in **this
repository** — `claude-telegram-kit`. This file documents what the kit is,
how its pieces fit together, and the conventions to follow when changing it.

> Scope note: this file is about developing the *kit*. It is **not** the
> per-container `CLAUDE.md` that gets generated into each bot's cwd — those
> come from `templates/{default,coder,researcher}.md`. Don't confuse the two.

---

## What this project is

`claude-telegram-kit` is the operational glue for running [Claude Code](https://claude.com/claude-code)
as one or more persistent Telegram assistants. Each "container" is an
independent Claude Code session bound to its own Telegram bot, running
unattended in tmux, isolated from every other container.

It is **not** an application with a build step. It is:
- one Python CLI (`scripts/claude-bg.sh`, the `clbg` command),
- a set of templates that get scaffolded into each container,
- a patch against the upstream Telegram plugin,
- and documentation.

The kit deliberately does **not** fork the Telegram plugin, add
systemd/Docker, or implement token rotation / webhook mode. See the
"deliberately doesn't do" section of `README.md` before proposing any of
those.

---

## Repository layout

```
claude-telegram-kit/
├── scripts/
│   └── claude-bg.sh          # clbg — the entire CLI, single-file Python 3 (~1130 lines)
├── templates/                # scaffolded into each container at `clbg new`
│   ├── default.md            # per-container CLAUDE.md persona (general)
│   ├── coder.md              # per-container CLAUDE.md persona (coding)
│   ├── researcher.md         # per-container CLAUDE.md persona (research)
│   ├── on-stop.sh            # Stop-hook script template ({memory_dir} placeholder)
│   └── hooks-settings.json.tpl  # .claude/settings.json template ({on_stop_path} placeholder)
├── skills/
│   └── telegram-bg-setup/
│       └── SKILL.md          # invocable skill that walks a user through full setup
├── patches/
│   └── telegram-typing-indicator.patch  # persistent "typing…" indicator for the plugin
├── docs/
│   ├── ARCHITECTURE.md       # how everything fits, state files, jsonl format — read this first
│   ├── MULTI-BOT.md          # running independent sessions with separate bots
│   ├── TROUBLESHOOTING.md    # every failure mode, with diagnostics
│   └── SECURITY.md           # allowlist hygiene, --dangerously-skip-permissions tradeoffs
├── README.md                 # user-facing overview, install, command reference
└── LICENSE                   # MIT (patch is derivative of Apache-2.0 upstream)
```

`scripts/claude-bg.sh` is the heart of the project — almost all logic lives
there. **`docs/ARCHITECTURE.md` is the canonical explanation** of how the
runtime pieces fit together; read it before making non-trivial changes.

---

## The `clbg` CLI

`scripts/claude-bg.sh` is a single-file Python 3.9+ program (despite the
`.sh` name and shebang `#!/usr/bin/env python3`). It is symlinked onto the
user's PATH as `clbg`. No dependencies beyond the standard library.

### Commands

```
clbg new <label> [--notes] [--persona] [--claude-md PATH] [--token TOKEN] [--allow IDS]
clbg link <label> <token>          # attach a bot token, verify via Telegram getMe
clbg start <label> [--bg] [--no-restart]    # fresh session (new UUID)
clbg resume <label> [--bg] [--no-restart]   # resume last session by explicit ID
clbg restart <label> [--bg] [--no-restart]  # stop + resume
clbg approve <label> <code|userid>          # approve a pairing code or add an allowlist ID
clbg attach <label>                # tmux attach
clbg stop <label>                  # kill tmux session, deactivate token
clbg list (ls)                     # fleet overview table
clbg status <label>                # detailed per-container status
clbg rm <label> [-y]               # delete container (confirm by typing label)
clbg exec <label> <prompt>         # one-shot `claude -p` in that container
```

Each command is a `cmd_<name>(args)` function wired up via argparse in
`build_parser()`. To add a command: add a `cmd_*` function, register a
subparser, set `func`. Keep the docstring at the top of the file in sync.

### Key invariants the code enforces

These are the bugs the kit exists to fix. Do not regress them:

1. **Always pass `--channels plugin:telegram@claude-plugins-official`.**
   Without it the plugin runs but Claude Code silently drops every message.
   Defined once as `BASE_CLAUDE_ARGS` — use it, don't hand-roll claude args.
2. **`--dangerously-skip-permissions` is required** for unattended runs (no
   human to answer permission prompts). The `access.json` allowlist is the
   real security boundary as a result — see `docs/SECURITY.md`.
3. **Never use `claude --continue`.** It resumes the most-recently-modified
   jsonl in the cwd's session pool and can hijack an unrelated session.
   Always resume by explicit `--resume <uuid>` (read from `lastSessionId`)
   or start with an explicit `--session-id`.
4. **Per-container cwd** (`~/.claude-bg/<label>/`) keeps each session pool
   single-tenant so #3 is safe.
5. **Pre-seed trust** in `~/.claude.json` at `clbg new` time
   (`inject_trust`): `hasTrustDialogAccepted`, `hasTrustDialogHooksAccepted`,
   `hasCompletedProjectOnboarding` all `true`. Otherwise first-run dialogs
   hang the detached session forever. This is the single most important trick.
6. **One bot token per container.** Telegram allows only one `getUpdates`
   consumer per token (409 Conflict otherwise). See token isolation below.

### Token isolation (the `.env` swap)

`containers.json` is the **single source of truth** for a bot token (the
`botToken` field). The plugin reads the token from each container's
`.env`, so `clbg` swaps it in and out around the session lifecycle:

- `.env` is created as `TELEGRAM_BOT_TOKEN=DISABLED` at scaffold time.
- `clbg link` stores the token in `containers.json` only (leaves `.env`
  DISABLED unless no session is running).
- `clbg start`/`resume` call `activate_token()` → write the real token to
  `.env` just before launching tmux.
- `clbg stop`/`restart`/`rm` call `deactivate_token()` → reset `.env` to
  DISABLED so no dead session keeps polling the token.
- The auto-restart wrapper also resets `.env` to DISABLED in its `cleanup`
  trap on exit.

If you touch start/stop/restart, preserve this activate/deactivate pairing.

### Auto-restart wrapper

By default `start`/`resume` run a generated `bash` wrapper
(`~/.claude-bg/<label>/run.sh`) inside tmux instead of bare `claude`. The
wrapper (`WRAPPER_TEMPLATE` / `_generate_wrapper`):
- resumes `lastSessionId` if its jsonl exists, else starts a fresh UUID,
- restarts claude automatically on exit (OOM, network, idle timeout),
- detects crash loops (`MAX_CRASHES=20`, `STABLE_SECONDS=300`),
- deactivates the token on wrapper exit.

`run.sh` is regenerated every start — **do not edit it by hand** (it carries
an "Auto-generated by clbg — do not edit manually" header). Change
`WRAPPER_TEMPLATE` in the Python instead. `--no-restart` runs bare `claude`
for debugging.

### State files clbg reads/writes

| File | Owner | Purpose |
|---|---|---|
| `~/.claude.json` | Claude Code | Master state hub. `clbg` only sets the 3 trust flags + reads `lastSessionId`/cost/tokens. Mutated via `with_claude_json_lock` (atomic + `.clbg.bak`). |
| `~/.claude-bg/containers.json` | clbg | Container registry + `botToken` source of truth. |
| `~/.claude-bg/<label>/` | clbg | Container cwd: `README.md` marker, `CLAUDE.md`, `memory/`, `.claude/settings.json`, `on-stop.sh`, generated `run.sh`, `restart.log`. |
| `~/.claude/channels/telegram-<label>/` | plugin | `.env` (token, 0600), `access.json` (allowlist), `approved/`. |
| `~/.claude/projects/<encoded-cwd>/*.jsonl` | Claude Code | Per-session event logs (reverse-engineered in ARCHITECTURE.md). |

All JSON writes go through `save_json_atomic()` (temp file + rename,
explicit mode). Secret-bearing files (`.env`, `access.json`, container
state dir) are `0600`/`0700`. Keep these permissions when adding code.

---

## Templates and scaffolding

`scaffold_cwd()` and `scaffold_state_dir()` copy `templates/` into a new
container at `clbg new`. Conventions:

- **Placeholders** are `{name}` and replaced by `str.replace`, not a
  templating engine. Current ones: `{label}` (persona files), `{memory_dir}`
  (`on-stop.sh`), `{on_stop_path}` (`hooks-settings.json.tpl`). After
  substitution the code checks for leftover `{...}` and warns.
- **Never overwrite** an existing file in a container — every scaffold step
  guards with `if not path.exists()`. Preserve that; users may have edited
  their CLAUDE.md or access.json.
- Persona templates live in `VALID_PERSONAS = ("default", "coder",
  "researcher")`. Adding a persona = add `templates/<name>.md` **and** the
  tuple entry.
- The per-container persona templates and their docs are written in
  **Korean**. Match the existing language of the file you're editing.

---

## The upstream patch

`patches/telegram-typing-indicator.patch` modifies the official plugin's
`server.ts` so the "typing…" indicator refreshes every 4.5s (Telegram caps a
single `sendChatAction` at ~5s) until the reply is sent, with a 30-minute
hard cap. Conventions:

- The patch is applied **locally** against the installed plugin
  (`~/.claude/plugins/cache/claude-plugins-official/telegram/<version>/`),
  not vendored or forked. A `server.ts.orig` backup is made before applying.
- Patched regions are bracketed with `// LOCAL PATCH` / `// === END LOCAL
  PATCH ===` markers so they survive (or can be re-applied after) upstream
  upgrades.
- The hardcoded plugin version path (`0.0.4`) appears in `README.md`,
  `SKILL.md`, and `docs/`. If upstream bumps, those references must move
  together.

---

## Conventions & style

- **Python**: standard-library only, `from __future__ import annotations`,
  type hints throughout, atomic JSON writes, `die()`/`info()` for
  user-facing output, ANSI color helpers (`green`/`red`/`dim`/...) that
  no-op when stdout isn't a TTY. Match the existing terse, comment-the-why
  style.
- **Bilingual codebase**: comments, doc sections, and user messages are a
  mix of English and Korean. The split is intentional (newer features and
  per-container persona content tend to be Korean). When editing a file or
  function, **match its surrounding language** rather than translating.
- **Labels** must match `LABEL_RE = ^[a-zA-Z0-9][a-zA-Z0-9_-]*$`. Validate
  with `validate_label()`.
- **Tokens** must match `^\d{6,}:[A-Za-z0-9_-]{30,}$`. Never print a token,
  never commit one. `.gitignore` already blocks `.env`, `access.json`,
  `approved/`, `*.token`, `*token*.txt` — keep secrets out of the repo.
- Documentation tone: concrete, failure-mode-driven. The `README.md` "What
  this fixes" table and `docs/TROUBLESHOOTING.md` are the model — each entry
  is symptom → root cause → fix. New troubleshooting entries are the most
  valuable doc contribution (per `README.md` "Contributing").

---

## Testing & verifying changes

There is no automated test suite. Verify changes manually:

```bash
# syntax-check the CLI
python3 -m py_compile scripts/claude-bg.sh

# the CLI is runnable directly
python3 scripts/claude-bg.sh --help
python3 scripts/claude-bg.sh list

# full round-trip in a throwaway container (needs a real bot token to fully exercise)
python3 scripts/claude-bg.sh new testbot --notes "scratch"
python3 scripts/claude-bg.sh status testbot
python3 scripts/claude-bg.sh rm testbot -y
```

`clbg` mutates real user state under `~/.claude*` and `~/.claude-bg/`. When
testing destructive paths (`rm`, token swaps, trust injection), prefer a
throwaway label and remember `~/.claude.json.clbg.bak` is the backup. The
kit has only been verified on macOS; Linux/WSL testing is explicitly wanted.

---

## When making changes

- Read `docs/ARCHITECTURE.md` first for anything touching the runtime.
- Keep the top-of-file command docstring, `README.md` command reference, and
  `SKILL.md` in sync when you add/change/remove a command or flag.
- Don't regress the six invariants above — they are the entire reason the
  kit exists.
- Don't introduce new dependencies; the stdlib-only / tmux / bun footprint
  is a feature.
- Surface bot tokens, user IDs, or `access.json` contents to nobody — not in
  logs, not in commits, not in chat.
</content>
</invoke>
