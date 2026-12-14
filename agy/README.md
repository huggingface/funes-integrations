# funes-agy

An Antigravity plugin that gives Antigravity — the CLI (`agy`), desktop app, and IDE — the funes
read tools and keeps the memory current as you work.

Antigravity has an MCP client and a plugin system shared across all three surfaces under
`~/.gemini/config`: the read tools are `funes mcp` registered with `agy mcp add` (a session sees
whatever `tools/list` returns, the surface of the funes binary on PATH), and the automation is one
plugin at `~/.funes/agents/agy/agy-plugin`, installed with `agy plugin install`, which runs a copy
of it from `~/.gemini/config/plugins/funes`. It carries the hooks and a small skill that names funes
as the user's memory and says when to use it. `agy` writes Antigravity's configuration. funes never
does. `Stop` indexes the turn just completed. With a memory bound, `SessionStart` publishes, and so
does a turn once the last push is an hour old: Antigravity has no hook at the end of a session. How
the hooks work is in this repository's [README](../README.md#how-the-bundles-automate).

What the hooks write (their log, the mark of their sweeps, the push stamp) goes in one shared data
directory, `~/.gemini/antigravity-cli/plugin_data/funes`, outside the copy Antigravity runs (which a
reinstall replaces whole) and rather than each surface's own `PLUGIN_DATA`, so the CLI, desktop app
and IDE share one mark and never clobber one another's state. So does the working directory named to
the hooks for each session: Antigravity writes none into its transcripts, and funes tells a
session's repository from it. A session written before the install has none.

## Platforms

Officially supported on macOS, Linux (WSL2 included) and Windows.

## Install

Once `funes` is on your PATH:

```sh
funes add agy
```

funes installs the plugin from its published release and brings it to the newest one on every run;
`funes add agy --from ./agy` installs this checkout's copy, which then runs as installed until named
again. An `agy` that fails to install the plugin stops the install rather than leaving it silently
unindexed. On Windows, close the Antigravity desktop app, IDE, or editor extensions while
`funes add agy` runs: `agy plugin install` stages and renames the plugin under
`~/.gemini/config/plugins`, which Windows refuses while a running Antigravity hub watches that
directory.

`funes add agy` also converts the transcripts Antigravity has already written across the CLI,
desktop app, and IDE, under `~/.gemini/{antigravity-cli,antigravity,antigravity-ide}/brain`. It
shares a mark with the hooks' sweeps, so a re-add reads only the transcripts written since the last
of either, and leaves out each one whose last turn the local memory holds, as its `funes sessions`
row says (funes 1.9.0 and newer). Those rows are kept with the mark, in the shared data directory. A
session listed there and gone from the memory since has the whole history read again.

## Remove

```sh
funes remove agy
```

Removes the plugin, the MCP registration, and the `plugin_data/funes` directories across
Antigravity's surfaces, which `agy plugin uninstall` leaves behind. Your memory and Antigravity's
own transcripts are untouched.

## Requirements

- `funes` 1.15.0 or newer on `PATH` (set `FUNES_BIN` to override the binary path). The turns name
  the model of each reply and whether each call failed, which an older funes refuses, so
  `funes add agy` checks the version before it installs anything.
- `agy` on `PATH`, with plugins; without it the files are prepared and the commands to register
  them printed.
- On macOS and Linux, a stock `jq`, 1.6 or newer: the converter is jq, and there is nothing to
  capture without it. macOS 15 and newer ship one. Elsewhere, `apt install jq`, `dnf install jq`,
  `apk add jq`. `funes add agy` checks that the jq on PATH converts a transcript the way funes reads
  it before it installs anything.
- A funes memory the binary can read — local, or a live `hf://` remote (needs network + an HF
  token for a private remote). Which one is funes's to bind:
  [docs/add.md](https://github.com/huggingface/funes/blob/main/docs/add.md#binding-a-memory).

## Converting by hand

The hooks' converter also converts transcripts they never saw, such as an archive or a colleague's
export. It turns one transcript into a turns file, with the session and turn ids the hooks give it,
and prints to stdout when it is given no output path. It needs jq:

```sh
~/.funes/agents/agy/agy-plugin/convert [--session-id <id>] [--cwd <dir>] <transcript_full.jsonl> [out.funes.jsonl]
```

In this checkout it is `agy/agy-plugin/convert`. Antigravity keeps a conversation's transcript at
`brain/<conversation id>/.system_generated/logs/transcript_full.jsonl`, and the converter takes the
session id from that path. Out of that layout, it takes the file's stem, or `--session-id`.
Antigravity writes no working directory into a transcript, so `--cwd` gives the one the conversation
ran in. `transcript.jsonl`, beside it, is a compact copy whose long outputs Antigravity cuts short.
Convert into a directory of your own, then run `funes index` on that directory:

```sh
for t in /archive/.gemini/antigravity*/brain/*/.system_generated/logs/transcript_full.jsonl; do
    [ -f "$t" ] || continue
    id=${t%/.system_generated/logs/transcript_full.jsonl}
    id=${id##*/}
    ~/.funes/agents/agy/agy-plugin/convert "$t" ~/imports/"$id".funes.jsonl
done
funes index ~/imports
```

On Windows the converter is `convert.ps1`, which makes the same turns, run by Windows PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File $HOME\.funes\agents\agy\agy-plugin\convert.ps1 <transcript_full.jsonl> [out.funes.jsonl]
```
