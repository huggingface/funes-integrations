# funes-claude

A Claude Code plugin that gives Claude Code the funes read tools and keeps the memory current as
you work.

Claude Code has an MCP client, so the read tools are `funes mcp` registered user-wide with
`claude mcp add -s user`: a session sees whatever `tools/list` returns, the surface of the funes
binary on PATH. Claude Code has a plugin system, so the skill and automation live in a plugin at
`~/.funes/agents/claude/claude-plugin`, registered with `claude plugin marketplace add` +
`claude plugin install`; Claude's loader activates its hooks — funes never edits your
`settings.json`. `Stop` indexes the turn just completed. `SubagentStop` indexes the sub-agent's
own transcript, and leaves the session's to the session's `Stop`. A turn also converts what no
hook did, once it has gone 5 minutes without a write. With a memory bound,
`SessionEnd` and `SessionStart` publish, and so does a turn once the last push is an hour old.
How the hooks work is in this repository's [README](../README.md#how-the-bundles-automate).

The plugin's funes skill guides searches for earlier answers, including filtering out tool output,
reading surrounding turns, and checking the indexing backlog when recent work is missing.

## Platforms

Officially supported on macOS, Linux (WSL2 included) and Windows.

## Install

Once `funes` is on your PATH:

```sh
funes add claude
```

funes installs the plugin from its published release and brings it to the newest one on every run;
`funes add claude --from ./claude` installs this checkout's copy, which then runs as installed until
named again. Re-running `funes add claude` refreshes the plugin: Claude keeps a plugin's content
until it is reinstalled, so the plugin is uninstalled and installed again. An install from before
the registry, at `~/.funes/integrations/claude-plugin`, is unregistered and deleted on sight.

`funes add claude` also converts the transcripts Claude Code has already written. It shares a mark
with the hooks' sweeps, so a re-add reads only the transcripts written since the last of either
(from 5 minutes before it, when that was a turn), and leaves out each one whose last turn the local
memory holds, as its `funes sessions` row says (funes 1.9.0 and newer). Those rows are kept with
the mark, beside the scripts. A session listed there and gone from the memory since has the whole
history read again. A session the memory holds without the messages typed while Claude was working
keeps that numbering, and never gets them.

## Remove

```sh
funes remove claude
```

Removes the plugin, its marketplace registration, the MCP registration, and the installed files.
Your memory and Claude Code's own transcripts are untouched.

## Requirements

- `funes` 1.15.0 or newer on `PATH` (set `FUNES_BIN` to override the binary path). The turns name
  the model of each reply and whether each call failed, which an older funes refuses, so
  `funes add claude` stops and asks you to update it. When an earlier release is installed, funes
  has replaced its files by then, so Claude Code's next turns wait to be indexed until you do.
- `claude` on `PATH`; without it the files are installed and the commands to register them printed.
- On macOS and Linux, a stock `jq`, 1.6 or newer: the converter is jq, and there is nothing to
  capture without it. macOS 15 and newer ship one. Elsewhere, `apt install jq`, `dnf install jq`,
  `apk add jq`. `funes add claude` checks that the jq on PATH converts a transcript the way funes
  reads it before it installs anything.
- On Windows, Claude Code 2.1.139 or newer, whose command hooks take `args`: the hooks name
  `powershell.exe` and its arguments, which Claude Code starts with no shell.
- A funes memory the binary can read — local, or a live `hf://` remote (needs network + an HF
  token for a private remote). Which one is funes's to bind:
  [docs/add.md](https://github.com/huggingface/funes/blob/main/docs/add.md#binding-a-memory).

## Converting by hand

The hooks' converter also converts transcripts they never saw, such as an archive or a colleague's
export. It turns one transcript into a turns file, with the session and turn ids the hooks give it,
and prints to stdout when it is given no output path. It needs jq:

```sh
~/.funes/agents/claude/claude-plugin/funes/convert <transcript.jsonl> [out.funes.jsonl]
```

In this checkout it is `claude/claude-plugin/funes/convert`. Convert into a directory of your own,
then index that directory:

```bash
for t in /archive/.claude/projects/*/*.jsonl; do
    ~/.funes/agents/claude/claude-plugin/funes/convert "$t" ~/imports/"$(basename "$t" .jsonl)".funes.jsonl
done
funes index ~/imports
```

On Windows the converter is `convert.ps1`, which makes the same turns, run by Windows PowerShell:

```powershell
$convert = "$HOME\.funes\agents\claude\claude-plugin\funes\convert.ps1"
foreach ($t in Get-ChildItem D:\archive\.claude\projects\*\*.jsonl) {
    powershell -NoProfile -ExecutionPolicy Bypass -File $convert $t.FullName "$HOME\imports\$($t.BaseName).funes.jsonl"
}
funes index $HOME\imports
```
