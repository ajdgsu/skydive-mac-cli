# How task replies work

On supported installations, Skydive puts the result in the title of the current task. The CLI reads that title without opening a separate reply window. **Both the request and the answer may be visible and retained on your Mac.** Keep sensitive data out of tasks. Pass `--panel` or `--shortcut` to bypass the task database entirely.

## Choosing a mode

An ordinary request checks for a compatible local store. If unavailable, the CLI uses the shortcut or a visible panel. Explicit `--title`, `--no-activate` and `--keep-open` require title support. Selection always happens before submission.

```sh
./build/skydive-mac-cli --check --json
./build/skydive-mac-cli --keep-open "Read the selected tab’s title. Leave it unchanged."
./build/skydive-mac-cli --no-activate --format lines "List the visible headings in order."
```

The first desktop task may briefly activate Skydive when opening the composer. The CLI attempts to restore the prior app. A warm composer can accept the next request while another app stays in front. `--no-activate` requires that state. Skydive still sees the desktop and can switch apps when doing its work.

## Correlating a reply

The CLI asks Skydive to end the task with a one-line title such as `OK Harbor Point, 09:16, platform 07 A1B2C3D4`. A blocked task uses `NO` and a short reason. A task needing a user decision uses `ASK` with the question, work already done and remaining steps, then ends without waiting. Both exit with code 4 (`blocked` or `clarification`). In JSON, `feedback` carries the verified title text separately from success. If shutdown is unconfirmed after parsing, code 2 and `stop_unconfirmed` take precedence; any available feedback is informational only. Never replay a request based on feedback. The ending marker is random for each run. It helps detect missing or truncated replies. It cannot establish whether the answer is true.

On this build of Skydive, a local SQLite database contains the typed request, state and title. The CLI requires a single supported profile, opens the database read-only, and records the highest existing task ID before sending. It only accepts a newer typed task with the exact submitted prompt and a consistent task and submission ID. It waits for a completed state and validates both ends of the title. It never reads conversation history to retrieve a reply.

The CLI focuses Skydive's editor with Accessibility when possible. It sends a short prefix directly to the signed app, verifies what arrived, inserts the remaining text, checks the complete draft, then sends Return once. If the reply is missing or malformed, it reports the failure. It never resubmits to get another reply.

## Tables and multiple lines

The CLI accepts up to 64 KiB for a complete task title including status and marker. The real limit depends on Skydive. A live test returned 6,144 bytes exactly. For larger outputs, request only the relevant columns or use the reply window.

- `--format json` requests a compact object or array and checks the syntax and duplicate keys. Verify that the fields satisfy your task.
- `--format lines` requests an array of strings. The CLI joins them with line feeds. Empty items preserve blank lines.
- The default text mode can also reconstruct lines if Skydive marks them as a list. Use the explicit format if you depend on that structure.

See the [operating guide](usage.md) for failure recovery and the [prerelease tests](benchmarks.md) for accuracy and timing. The title reader depends on Skydive’s undocumented SQLite schema 4. It opens the database read-only and requires a single recognized profile with active WAL files. The CLI does not modify the app or use credentials.
