# funes-copilot

A [funes](https://github.com/huggingface/funes) integration for GitHub Copilot CLI. It follows funes's
[integration contract](https://github.com/huggingface/funes/blob/main/CONTRIBUTING.md#the-integration-contract)
and installs with `funes add copilot --from <this directory>`.

## What it does

- **Read tools:** registers `funes mcp` as the `funes` server in `~/.copilot/mcp-config.json`, so Copilot
  can use `recall`, `get`, `sessions`, `sketch`, `scan` and `status`.
- **Per-turn indexing:** hooks in `~/.copilot/hooks/funes-copilot.json` (`sessionStart`, `agentStop`,
  `sessionEnd`) convert changed sessions into `~/.funes/spool/copilot/` and run
  `funes index --harness copilot`. The hook returns immediately and does the work in a detached process.
- **History:** `setup add` converts the sessions Copilot has already written.
- **Local only:** nothing is pushed anywhere. Session transcripts can contain secrets and source code, so
  publishing to a Hub memory is deliberately not wired in. Bind a memory yourself with `funes bind` if
  you want one, after your security team agrees.

Setup edits only the `funes` entry of `mcp-config.json` (a one-time backup is kept beside it as
`mcp-config.json.pre-funes`) and its own hooks file. `funes remove copilot` undoes both.

## Install

```powershell
funes add copilot --from .\copilot
```

funes asks for confirmation before running a bundle it did not publish.

## Requirements

- `funes` on PATH, or `FUNES_BIN` pointing at it. On this machine, check that Windows lets it run.
- Node.js on PATH. The converter and hooks use only Node built-ins.
- Copilot CLI with hooks support (hook files in `~/.copilot/hooks/`).

## Converting by hand

```powershell
node .\copilot\convert.mjs <events.jsonl | session-dir | session-state-root> <out-dir>
funes index <out-dir>
```

Ids are stable across re-runs: `session_id` is the session folder name, `turn_uuid` is the event id (the
message id for assistant messages), and `seq` is the emission order of the append-only log.

## Mapping

| Copilot event | funes turn |
| --- | --- |
| `user.message` (`content`) | `user`, `text` |
| `assistant.message` | `assistant`: `thinking` (`reasoningText`), `text`, one `tool_use` per tool request |
| `tool.execution_complete` | `tool`: `tool_result`, `is_error` from `success`, tool name from the request |

Empty messages are skipped.

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File test\run.ps1
```

They need no funes binary: a fake `funes` records its arguments, and the install goes into a temporary
`COPILOT_HOME` and `FUNES_HOME`.
