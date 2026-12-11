# funes-pi

A [pi](https://github.com/earendil-works/pi) extension that gives pi the funes
read tools and keeps the memory current as you work.

pi has no MCP client, so the extension *is* one: it spawns `funes mcp` once over
stdio, keeps it warm for the session, and forwards each call as an MCP
`tools/call`. Same `funes mcp` surface every other agent integration consumes —
just fronted by a thin pi tool. Which tools those are isn't listed here: it
registers whatever `tools/list` returns, so a pi session sees exactly the surface
of the funes binary on PATH. funes's server instructions, which say when to consult
the memory, go in pi's system prompt as a `<funes>` section, where other MCP clients
put them too. pi has these sections from 0.86.0 on: an older pi gets the tools alone.

pi exposes its lifecycle to extensions, so the automation rides in the same
extension: `turn_end` converts the turn just completed and indexes it, and — with
a memory bound — `session_shutdown` publishes, as does `session_start` when the
process is fresh (its other starts follow a shutdown that just published). With
a memory bound, a turn publishes too, once the last push is an hour old.
Nothing outside `~/.funes/agents/pi` is configured. How the hooks work is in
this repository's [README](../README.md#how-the-bundles-automate).

## Platforms

Officially supported on macOS, Linux (WSL2 included) and Windows.

## Install

Once `funes` is on your PATH, one command extracts this extension to a fixed
`~/.funes/agents/pi` and registers it with pi, user-wide:

```sh
funes add pi
```

funes installs the extension from its published release and brings it to the
newest one on every run; `funes add pi --from ./pi` installs this checkout's
copy, which then runs as installed until named again.

`funes add pi` also converts the sessions pi has already written, with the first of `node`, `bun`
or `deno` on PATH. With none of them, the extension converts them itself the next time pi starts.

For development you can also install the package directly with `pi install ./pi`,
or load it for a single run with `pi -e ./pi`.

## Remove

```sh
funes remove pi
```

Unregisters the extension and takes the whole install with it. Your memory and
pi's own sessions are untouched.

## Requirements

- `funes` 1.15.0 or newer on `PATH`, or where its installer puts it, `~/.local/bin` (set
  `FUNES_BIN` to override the binary path). The turns name the model of each reply and whether
  each call failed, which an older funes refuses, so `funes add pi` stops and asks you to update
  it. When an earlier release is installed, funes has replaced its files by then, so pi's next
  sessions wait to be indexed until you do.
- pi >= 0.84.0, which is where pi validates the nullable-union arguments the funes tool schemas
  declare. `funes add pi` refuses to register the extension on an older pi rather than leave you
  with tools that reject their own calls.
- A funes memory the binary can read — local, or a live `hf://` remote (needs network + an HF
  token for a private remote). Which one is funes's to bind:
  [docs/add.md](https://github.com/huggingface/funes/blob/main/docs/add.md#binding-a-memory).
  `FUNES_MEMORY` overrides it for a run: forwarded as the `funes mcp <memory>` positional, and used
  as the publish target.

The extension declares no dependencies: it talks to `funes mcp` over stdio and to pi through the
extension API pi's loader provides.

## Converting by hand

The extension's converter also converts sessions it never saw, such as an archive or a colleague's
export, with the session and turn ids the extension gives them. Handed a sessions root, it converts
every session under it:

```sh
node ~/.funes/agents/pi/convert.mjs <session.jsonl | sessions-root> <out-dir>
```

In this checkout it is `pi/convert.mjs`. Then run `funes index` on the output directory.
