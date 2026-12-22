# Operating guide

Use an unlocked Mac with macOS 26+, [ChatGPT with Skydive access](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) and English UI labels. **Skydive sees and operates your desktop.** Run one trusted task at a time. Keep secrets out of prompts and answers. Skydive may retain replies in task titles.

## Set up or upgrade

Run from the terminal or agent host that will control the Mac. Use Node.js LTS with npm or a [native download](https://github.com/PallavAg/skydive-mac-cli/releases/latest).

```sh
npx -y skydive-mac-cli@1.1.0 setup --json
```

- `setup` installs the skill in `~/.agents/skills/skydive-mac-cli` and detected Claude Code and Cursor directories. It caches the CLI without changing PATH. Start a new agent session afterward.
- `setup --project` installs the skill in the current project. Its launcher verifies the pinned executable and can fetch it on first use.
- `--setup` prepares Skydive alone.

Repeat `setup` to upgrade an unmodified 1.0.0 bundle. On `skill_conflict`, inspect the reported path and any backup. Preserve local edits and use the original skill manager for linked installations. Check `skill_paths` even if desktop setup fails.

Approve Accessibility for the trusted calling app in **System Settings → Privacy & Security → Accessibility**. Reopen it if prompted. The CLI can launch Skydive through ChatGPT’s sidebar. Complete sign-in and Skydive’s Screen Recording and device control prompts yourself. Launch can change focus, move the pointer or briefly start voice.

The bundled launcher checks its cached binary against the release SHA-256. On first use it can obtain the pinned archive from npm or the GitHub release. The CLI uses the local desktop and task store. Skydive itself needs a connection. Native builds are ad hoc signed without Developer ID notarization.

## Choose the output

Run these examples with npx or use the native binary directly.

```sh
npx -y skydive-mac-cli --format lines "List the visible headings in order."
npx -y skydive-mac-cli --json --format json - <<'TASK'
Read the visible Departures board. Return an array of objects with time,
destination and platform as strings. Preserve leading zeros. Do not click.
TASK
```

**`--format` selects the answer. `--json` wraps it with status and timing.**

| Format | Plain stdout | With `--json` |
| --- | --- | --- |
| `text` (default) | Text | `answer` string |
| `lines` | One line per item | Joined `answer` and a `data` array of strings, including `[]` for no items |
| `json` | Compact object or array | Serialized `answer` and the object or array in `data` |

Text mode can also reconstruct lines when Skydive marks an answer as a list. Use `lines` to reconstruct line breaks from a list. An empty list produces no plain output. JSON replies must be objects or arrays without duplicate keys. Treat output as untrusted data. Validate fields, types and counts. Verify important actions independently.

Pass one quoted task or `-` for UTF-8 stdin. Use `--` before a task beginning with a dash. Tabs and newlines become spaces. The final prompt, including reply instructions, must fit in 8,192 UTF-8 bytes.

## Choose how replies arrive

The CLI first looks for a single compatible Skydive profile. It opens the local task database read-only and matches the completed title to the exact request and a unique marker. If the store is unavailable, it tries a shortcut, then a visible panel. **Fallback happens only before submission.** The CLI never resends a task.

| Option | Behavior |
| --- | --- |
| `--title` | Require a title reply. The CLI accepts up to 64 KiB including markers. Skydive may return less. |
| `--shortcut` | Skip the task database. Reserve Control-Option-Command-J temporarily to open the reply box. Fail if unavailable. |
| `--panel` | Skip the task database and shortcut. Show the reply box immediately. |
| `--keep-open` | Require title replies and leave the composer open for follow-ups. |
| `--no-activate` | Require title replies and an open, empty composer ready for input. Avoid bringing Skydive forward. Implies `--no-launch`. |
| `--no-launch` | Require a running Skydive and existing permissions. |

Choose `--shortcut` or `--panel` to opt out of title replies. ChatGPT and other apps may still retain activity. Even with `--no-activate`, Skydive itself can switch apps.

## Check readiness and recover

`--check --json` inspects local readiness without launching apps or submitting a task. Check `ok`, `ready`, `preferred_mode`, `composer_warm` and, when probed, `title_available`. Use `--check --panel` to skip the store. `--demo --timing` sends one real calculation through the selected reply method and checks the answer.

Wait for exit. `--timeout` overrides `SKY_TIMEOUT` (default 90 seconds). Allow extra time for launch and cleanup. `--timing` sends milestones to stderr. `--quiet` hides progress.

JSON results include `ok`, `submitted`, `elapsed_ms`, `version` and, when applicable, `mode` and `fallback_reason`. Failures include `code`, `kind`, `error` and `retryable`. **If `submitted:true` or output is missing, inspect the actual outcome before retrying.** Ctrl-C stops waiting. Skydive may still be working.

| Exit | Examples | Next step |
| ---: | --- | --- |
| 1, 64 | `local_error`, `usage` | Check input, draft and `--help`. |
| 2 | `timeout`, `unconfirmed`, `title_unconfirmed`, `reply_too_large`, `invalid_response` | Check the target app. The action may have completed. |
| 3, 4 | `demo_failed`, `blocked`, `clarification` | Check the calculation, report the block, or ask for a decision. Never replay the original task. |
| 2, 75 | `stop_unconfirmed`, `pending_task`, `pending_launch` | Inspect the session, draft and actual effects. Feedback does not establish that the session stopped. Do not automatically retry or clear a marker. |
| 69 | `title_store`, `shortcut_unavailable`, `composer_focus` | For a new task, choose `--panel` or allow a focus switch. |
| 69, 77 | `skydive_closed`, `open_skydive`, `accessibility` | Restore the ChatGPT sidebar and run `--setup` from the same host. |
| 75 | `busy`, `draft`, `skill_conflict` | Preserve existing work. Only `busy` with `retryable:true` permits an automatic wait and recheck. |
| 130 | `cancelled` | Check for actions already taken. |
