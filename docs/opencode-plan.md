# opencode integration: implementation plan

Status: third draft, not reviewed, not implemented. Decision 1, Code Mode (on, opencode's default)
and the plugin's test against a real opencode are settled. Step 0 ran on 2026-12-30 against opencode
2.7.0 and 2.2.0 on macOS: [Step 0 results](#step-0-results) answers its items 1 to 10, and changed
decisions 2 and 3, the plugin and the worker. Windows (item 11) is open. A fact marked "source" comes from reading opencode's source at v2.7.0
([anomalyco/opencode](https://github.com/anomalyco/opencode), formerly `sst/opencode`), and every
other opencode fact from a Step 0 run.

## Purpose

`funes add opencode` should give opencode what the maintained bundles give their agents: the funes
read tools, its history converted at install, each turn indexed as it ends, and a push at the
session boundaries when a memory is bound.

- opencode has two community bundles today, both on contract 1 ([COMMUNITY.md](../COMMUNITY.md)):
  - `0x7067/funes-opencode`, by its code, captures nothing after install on opencode 2.x. Its
    default export leaves `setup` empty, and `setup` is the only hook 2.x calls. Its SQLite reader
    also misses the assistant content 2.4.0 and later write.
  - `balcsida/opencode-funes` works on 1.18.29 and later, and on 2.x. It writes no `model` or
    `is_error`, has no hourly push and no Windows support, and reads full histories through
    opencode's undocumented `service.json`.
- The planned contract-2 bump in funes (strict equality, funes `docs/backfill-plan.md`) leaves a
  contract-1 bundle refused by `funes add` until its author releases contract 2. A maintained
  bundle gives opencode users a path that does not wait on them.
- funes dropped `funes add opencode` in July (`1eea6d3a`), because it registered recall only and
  never indexed opencode's sessions. This bundle does both.

## Constraints

- **opencode's own runtime only.** opencode is a Bun-compiled binary that imports its plugins into
  its own process. The plugin, the worker and the converter are JavaScript that imports nothing but
  `node:` builtins. Nothing is installed for funes: no node, bun, jq, sqlite3, python or npm
  package. `setup` and `setup.ps1` are the exception, as the
  [README](../README.md#what-a-bundle-runs-on) says.
- **opencode's config files are never edited.** funes's July target met JSONC comments, two file
  names and `$OPENCODE_CONFIG` (`0bf0bd94`), and 0x7067's bundle still rewrites `opencode.json`
  whole.
- **opencode's SQLite tables are never read.** Their layout changed twice within 2.x
  (`session_part`, added in 2.2.2 and used by default from 2.4.0), which broke 0x7067's reader
  without an error.
- **No opencode server left running.** funes never leaves an opencode server running that the user
  did not start. opencode's background service has no idle exit, and most of opencode's CLI
  commands start it when it is down (item 5).
- **The contract as it is today:** contract 1 (`setup add [MEMORY]`, `setup remove`), the spool
  rules in funes's CONTRIBUTING.md, and turns that carry `model` and `is_error`, which needs funes
  1.15.0 or newer.

## Decisions

1 is decided, and so is Code Mode in 4. The rest are proposals to confirm. Step 0 changed 2 and 3.

1. **opencode 2.x only.** 1.x still gets releases (1.19.6 on 2026-11-17), but the 2.x installer
   replaces it, and 2.x reads and migrates 1.x data. Serving 1.x too would mean a second plugin API
   (`server()` and its hooks), a second read path (`client.session.messages`, or `opencode export`,
   which loads plugins and so runs this one again) and a second transcript dialect
   (`{info, parts}`). One default export can carry both APIs (opencode supports that from
   1.18.29), so 1.x stays possible later.
2. **Read through a private opencode server.** The worker starts
   `opencode serve --stdio --hostname 127.0.0.1 --port 0` with a password of its own, reads
   `GET /api/session` and `GET /api/experimental/session/<id>/export` over HTTP, then closes the
   server's stdin, which stops it. `opencode session export` and `opencode api` read the same
   routes, but they start the background service when it is down, and it then runs until
   `opencode service stop` (item 5). `--standalone` avoids that at 241 ms a session, where the
   private server answers in about 1 ms once it is up (item 9). The plugin context cannot read a
   full history: its `session` domain has `list`, `get` and `context`, and `context` starts at the
   last compaction.
3. **A small plugin, and a detached worker that does the work.** The worker runs on opencode's own
   binary (`process.execPath` with `BUN_BE_BUN=1`), as pi's worker does on a Bun-compiled pi. Every
   plugin instance receives every session's events, so each one hands the worker only the sessions
   of its own Location (item 3).
4. **The plugin registers the MCP server**, through `ctx.mcp.transform`, only when no `funes`
   server is configured. The editor lists the user's own servers, and a `set` replaces theirs (item
   2), so that check is what keeps a user's `funes` server. It leaves Code Mode on, opencode's
   default (decided): see [Code Mode](#code-mode).
5. **A `seq` ledger per session**, beside `setup`. Committing a revert deletes the messages from its
   boundary on (item 7), so numbering a session's turns afresh on each run would give a reverted
   turn's `seq` to the turn that replaces it (funes-jsonl.md, rule 4). balcsida's bundle keeps a
   ledger for the same reason.
6. **`model` is the model id** opencode recorded (`model.id`), without its provider, like the ids
   the other bundles write. The alternative is `providerID/id`, as opencode's `--model` spells it.
7. **No skill in the first release.** opencode puts an MCP server's `instructions` in the system
   prompt (`<mcp_instructions>`, item 2), which is what pi's extension does by hand.
8. **id and harness `opencode`.** Both community bundles use them too, and funes will not install
   over another publisher's `opencode` until `funes remove opencode`. Session ids are opencode's
   session ids and turn ids its message ids, as in both community bundles, so a turn a community
   bundle already indexed is deduplicated, unless its block list differs. 2.x keeps the ids of the
   sessions and messages it converts from 1.x (item 8).

## What the design uses from opencode 2.x

| Need | opencode 2.x | Step 0 |
|---|---|---|
| Load a plugin | a `.js` file in `~/.config/opencode/plugins/` (`$OPENCODE_CONFIG_DIR` replaces that directory), default export `{id, setup(ctx)}`. A running server reloads it, cleanup then `setup`, within a second of a change to that file or to the file it re-exports | item 1 |
| Where plugins run | the background service (`opencode serve --service`), or, for an `opencode run` with no service up, a private server that exits with the run. `setup` runs once per Location (a directory opencode serves), and its cleanup when the Location unloads | item 1 |
| Turn end | `session.execution.succeeded`, `.failed` and `.interrupted`, through `ctx.event.subscribe`, once per execution. The stream is the server's: every Location's instance receives every session's events, and execution events carry no location. `ctx.session.get({ sessionID })` returns the session with its `location.directory` | item 3 |
| Register an MCP server | `ctx.mcp.transform((editor) => editor.set(name, config))`. The registration lasts as long as the plugin instance, opencode restarts the server only when its config changes, and `environment` reaches the server's process | item 2 |
| MCP instructions | in the system prompt under `<mcp_instructions>` | item 2 |
| A session's full history | `GET /api/experimental/session/<id>/export`, here on a private `opencode serve --stdio`. That server prints `{"url": ...}`, takes `OPENCODE_PASSWORD` as the basic-auth password of the user `opencode`, and exits when its stdin closes | items 5, 9, 10 |
| Every session | `GET /api/session` (operation `session.list`): every project's sessions, sub-agents included, newest update first, a page at a time through `cursor.next` (50 by default, source) | item 6 |
| Message ids | `msg_` ids. An export lists messages in the order opencode delivered them, which is not always the order of their ids | items 3, 7 |
| Sub-agents | a background child session with `parentID` and its own execution events. The parent receives the child's last reply as a `synthetic` message, which starts another execution of the parent | item 3 |
| Run a script | `process.execPath` is the opencode binary, and `BUN_BE_BUN=1` makes it run a script as `bun` would | item 4 |
| Platforms | macOS, Linux and Windows, on x64 and arm64 (source: `docs/index.mdx`) | |

## Code Mode

opencode 2.x reaches every MCP server through Code Mode, unless the server sets `codemode: false`.
The plugin leaves it on, opencode's default (decided). The comparison, measured with funes
1.15.0+dev's MCP server and the stub model (item 12):

| | Code Mode, opencode's default | `codemode: false` |
|---|---|---|
| What the model sees | `- funes` in the catalog's list of namespaces, with no description, and the server's instructions after one line: "Use tools from this server through `execute` under `tools["funes"]`". `search({ namespace: "funes" })` returns the six tools with their signatures | six tools, `funes_get` to `funes_status`, with their full definitions in every request |
| What funes adds to each request | about 400 characters: the namespace line and the instructions | 11,265 characters: 10,949 of definitions and 316 of instructions, about 2,800 tokens |
| A recall | JavaScript run by the `execute` tool: `tools.funes.recall({...})`. One run can make several calls and filter their results | a `funes_recall` call |
| What enters the context | what the code returns | the whole result |
| What opencode stores | one `execute` call: `input.code`, the return value as text in `content`, and `metadata.toolCalls`, one entry per nested call, such as `{tool: "funes.recall", status, input}`. The input is left out when it is empty, and the output always | one `funes_recall` call, with its input and its output |
| What the converter writes | the code as a `tool_use` named `execute`, and its return value as the `tool_result` | the call's input and output, named `funes_recall`, as for every other agent |

- With Code Mode, the memory holds a recall as code and whatever that code returned. funes's calls
  are named in `metadata.toolCalls`, so they can be told apart from other `execute` runs without
  parsing the code. Codex's `exec` wrapper keeps no such record, which kept Codex's calls out of the
  November recall-cost analysis.
- Without it, every request carries the six definitions (most providers cache them), and the model
  cannot cut a result down before it enters the context.
- MCP namespaces get no description in 2.7.0 (source: `core/src/tool/mcp.ts`), so with Code Mode
  only the server's instructions tell the model what funes is.
- Not measured: the same recall tasks on a real model both ways, for their tokens and steps, and how
  often real 2.x sessions run opencode's own tools through `execute`. Neither changes the plugin or
  the converter, which writes every `execute` call as recorded.

## Architecture

### Layout

```
opencode/
  manifest.json            contract 1, id "opencode", label "OpenCode"
  README.md                Platforms, Install, Remove, Requirements, Converting by hand
  setup, setup.ps1
  plugin.js                what opencode loads
  convert.mjs              an exported session into a turns file: a module and a CLI
  funes-bin.mjs            copied from pi
  scripts/funes-index.mjs  the worker
  test/
```

The state it keeps beside `setup`, as pi's does: `memory`, `spool`, `seed-pending`, `swept`,
`seq/<session id>.json`, `scripts/pushed` and `scripts/funes-sync.log`.

Each bundle is released alone, so `funes-bin.mjs` and the index-and-push half of the worker are
copies of pi's.

### `setup add [MEMORY]`

1. Refuse a funes older than 1.15.0, and an opencode older than 2.2.0 (item 10), before touching
   anything.
2. Write `memory` and `spool` beside `setup`, as pi's does.
3. Write the plugin's entry, `<dir>/plugins/funes.js`: a marker line, then
   `export { default } from "<file URL of plugin.js>"`. `<dir>` is `$OPENCODE_CONFIG_DIR` when it
   is set, else `${XDG_CONFIG_HOME:-$HOME/.config}/opencode`. A `funes.js` or `funes.ts` there
   without the marker, or a symlink, is another bundle's: setup names it and stops. Both community
   bundles leave one behind.
4. Write `seed-pending`, which the plugin's next `setup` turns into a seed. A running service loads
   the plugin within a second of its entry appearing (item 1), so the seed starts at once when
   opencode is in use, and at opencode's next start otherwise. The seed runs from the plugin, not
   from `setup`, because only the plugin knows the version of the server it runs in (see
   [The worker](#the-worker)).

Nothing needs a restart.

### `setup remove`

Deletes the plugin's entry when it carries the marker, then the spool and the state files. A running
service unloads the plugin as soon as its entry goes (item 1), and with it the plugin's MCP
registration. opencode's config has nothing to undo.

### The plugin

```js
export default {
  id: "funes",
  setup(ctx) {
    ctx.mcp.transform((editor) => {
      if (!editor.get("funes")) editor.set("funes", { type: "local", command, environment })
    })
    // each execution event, when ctx.session.get gives this Location's directory:
    //   worker("--turn", sessionID, ctx.app.version, memory)
    // at start: worker("--seed", ctx.app.version) when seed-pending is there,
    //   worker("--publish", memory) when bound
    return () => {} // aborts the subscription, then worker("--publish", memory) when bound
  },
}
```

- `command` is `[funes, "mcp", memory]`, without `memory` when none is bound, and `environment`
  sets `HF_HUB_USER_AGENT_ORIGIN` to `funes; agent/opencode; agent_version/<ctx.app.version>`, as
  every bundle names itself in funes's Hub requests. It sets no `codemode`, so Code Mode stays on.
- An execution event names only its session, and every Location's instance receives it. The
  instance whose `ctx.location.directory` is the session's `location.directory` spawns the worker,
  and the others do nothing. With three Locations live, that took one turn from three workers to
  one (item 3).
- `setup` returns at once. The worker is spawned as pi spawns its own: detached, with no stdio and
  no window, in its own directory (the temporary directory on Windows), with `BUN_BE_BUN=1` and the
  funes `funes-bin.mjs` finds.
- The cleanup aborts the event subscription. A reload runs it before the new `setup` (item 1).

### The worker

| Call | From | What it does |
|---|---|---|
| `--turn <session id> <version> [MEMORY]` | an execution event of the Location's own session | converts that session, then each session updated since the last sweep, indexes, and pushes once the last push is an hour old |
| `--publish [MEMORY]` | a Location's start and cleanup | indexes, waiting out a turn's run, then pushes |
| `--seed <version>` | a Location's start, when `seed-pending` is there | converts every session, then indexes, then deletes `seed-pending` |

- **Reading.** A run that converts starts one private server,
  `[process.execPath, "serve", "--stdio", "--hostname", "127.0.0.1", "--port", "0"]`, with a random
  `OPENCODE_PASSWORD` and without `BUN_BE_BUN`, which would make the binary take `serve` for a
  script to run. It reads the URL the server prints, lists sessions with `GET /api/session` and
  `cursor.next`, exports each with `GET /api/experimental/session/<id>/export`, then closes the
  server's stdin. A worker that dies closes it too, so no server outlives it.
- **The version check.** Before starting that server, the worker compares the version
  `<process.execPath> --version` prints with the one the plugin passed. They differ after opencode
  is upgraded in place while its service still runs the old version. A server started from the new
  binary would then migrate the database under the running one (2.x migrates its schema at a
  server's start, item 8), so the worker writes nothing and logs why. Once the service restarts on
  the new version, the next turn reads its whole session again.
- **1.x sessions.** The seed first reads `GET /api/experimental/migration/v1` until it says
  `completed`, because a 2.x server converts 1.x sessions in the background after it starts, and
  lists none of them until it is done (item 8). When it does not finish in time, `seed-pending`
  stays for the next start.
- **Locks.** One conversion per session runs at a time (a lock directory), so the ledger has one
  writer. The seed takes a lock of its own, since every live Location sees `seed-pending`.
- Converting one session runs `convert.mjs` on its export, and writes `<spool>/<id>.funes.jsonl`
  under a temporary name it renames into place, stamped with the session's update time.

### The converter

One turn per message, in the export's order. The mapping, checked against the exports of Step 0's
sessions:

| opencode message | turn |
|---|---|
| `user` | `user`: its `text` as a `text` block. `files` are left out (Step 0 attached none). A sub-agent's first message starts with opencode's own line, "You are a subagent spawned by another session.", and is written as recorded. |
| `assistant` | `assistant`, with `model` from `model.id`. Each model step is its own message. Its `content` in order: `text` as `text`, `reasoning` as `thinking` (Step 0's stub sent none), and `tool` as a `tool_use` (`state.input` as JSON, `name`, `id` as `tool_use_id`) followed, once settled, by a `tool_result`: the text of `state.content`, or `state.error.message` with `is_error: true` when `state.status` is `error`. |
| `synthetic` | `system`: its `text`, such as a sub-agent's `<background-result>` |
| `system` | `system`: its `text`. 2.x adds one when it converts a 1.x session |
| `compaction` | `system`: its `summary`, when its `status` is `completed` |
| `shell`, a command the user ran | `user`: `command` as a `tool_use` and `output.output` as a `tool_result`, both named `shell` |
| `idle` | none. It closes an execution, with its `outcome` |
| `skill`, and agent, model and location switches | not seen in Step 0: settled against real exports in Commit 1 |

- `session_id` is the session's id, `cwd` its `location.directory`, and `harness` is `opencode`.
- `turn_uuid` is the message id. The export records no parent message, so `parent_uuid` is left
  out.
- `ts` is `time.created`, in RFC 3339 UTC.
- A block whose text is blank by Rust's `trim` is dropped, as pi's converter does, and a message
  that makes no block makes no turn.
- **Unfinished turns wait.** An assistant message without `time.completed`, or holding a tool whose
  `state.status` has not settled, ends the file: it and every later message wait for the next run.
  funes leaves the text out of a chunk's id, so a turn written before it finished would keep its
  partial text forever, or have its blocks renumbered (funes-jsonl.md, rules 2 and 4). A step that
  failed or was interrupted has `time.completed`, `finish: "error"` and an `error`, and an `idle`
  follows it (item 7), so no session waits for good.
- **`seq` comes from the ledger,** in the export's order, which is the order of delivery (item 3).
  A message keeps the number it was first given, and a new one takes the next. A message a revert
  deleted is absent from the file, and funes keeps what it already holds.
- **A sub-agent is its own session**, converted by its own execution events and by the sweep.

### Contract 2

When funes moves to contract 2, `setup sessions DIR` is the worker's `--seed` writing into `DIR`,
with no index and no push. It ships with the other bundles' contract-2 releases. From a shell no
plugin names the service's version: `setup sessions` can learn it from `opencode service status`,
which never starts the service, then `opencode api server.info` when one is up (source).

## Step 0 results

Run on 2026-12-30 on macOS arm64, with the opencode 2.7.0 and 2.2.0 release binaries (checksums
checked) in scratch homes: `HOME`, the four `XDG_*` directories and `FUNES_HOME` inside a scratch
directory, and nothing else in the environment. A stub OpenAI-compatible model answered, a fake
`funes` recorded its calls and ran the real `funes mcp`, and a probe plugin loaded through a marker
entry. The probe and the stub are where the plugin's test starts.

1. **Loading.** The entry loads in the service and in `opencode run`. A running server reloads the
   plugin about 150 ms after a change to the entry or to the file it re-exports (its log shows a
   watcher on each), running the old instance's cleanup, then `setup`. It unloads the plugin when
   the entry goes. Neither `opencode reload` nor a restart is needed.
2. **MCP.** `ctx.mcp.transform` registers `funes`, and the server's instructions reach the system
   prompt, after Code Mode's line. The editor lists a `funes` server from the user's config, and a
   `set` replaces it, so the plugin's check is needed. A user's server added later wins without the
   plugin's `setup` running again. `environment` reaches the server, which runs in the Location's
   directory with the service's environment.
3. **Events.** One execution event per execution, on success, on failure
   (`session.execution.failed`, with the provider's error) and on interruption
   (`session.execution.interrupted`, `reason: "user"`). A sub-agent's session has its own, and its
   result starts another execution of the parent: two workers for one parent started 58 ms apart,
   which the per-session lock covers. Every Location's instance receives every session's events.
   With three Locations live, one turn spawned three workers. Execution events carry no location,
   where `session.step.*` and `session.inbox.*` do. Filtering on `ctx.session.get` left one worker
   per turn.
4. **The worker.** `process.execPath` with `BUN_BE_BUN=1` runs a script detached (Bun 1.4.4 in both
   versions), and the script outlived the turn, the private server's exit and
   `opencode service stop`. Not run: the TUI's exit (the TUI is a client of the service the plugin
   runs in), and an npm install. By its source, the npm package `@opencode/cli` installs a Node
   launcher that spawns the native binary, so `process.execPath` is that binary there too. The
   Node build, `@opencode/cli-node`, is published for dev builds only (source), and Desktop runs the
   service from its bundled `opencode-cli` or one on `PATH` (source).
5. **Export.** `opencode session export` takes 64 to 150 ms through a running service. When none
   runs, it starts the background service, which then stays: the service has no idle exit, and it
   keeps the environment of whatever started it. `opencode api`, `session list`, `session delete`,
   `session import` and `reload` do the same (source), and only 2.7.0's `opencode run` does not
   (2.2.0's does). Serving an export does not start the plugin for the session's directory. The
   history before a compaction is complete: the export keeps every message, then a `compaction`
   message with the summary. The message types seen are in [The converter](#the-converter).
6. **Listing.** `GET /api/session` without `project` lists every project's sessions, a directory
   outside git included, and sub-agents with their `parentID`, newest update first. `--param` works
   with the operation id (`opencode api session.list --param limit=5`) and is ignored with a raw
   path, where a query string works. 320 sessions took 5 pages of 100.
7. **Revert and interruption.** A staged revert keeps every message in the export and adds
   `info.revert`. Committing it deletes the messages from its boundary on. Kept messages keep their
   ids, and new messages get new ones. An interrupted step keeps what it streamed, with
   `finish: "error"`, `error.type: "aborted"` and a completed time, and an `idle` with
   `outcome: "interrupted"` follows. A failed step is the same, with the provider's error.
8. **Upgrade.** A 1.19.6 session, opened by 2.7.0, kept its id and all 7 of its message ids, and
   gained one `system` message ("The available tools have changed..."). 2.x converts the 1.x store
   in the background once a server starts, and lists no 1.x session until it is done: a 0.24 s
   standalone export said "Session not found". `GET /api/experimental/migration/v1` reports
   `required`, `running` or `completed`. 1.x tool names are kept (`bash`).
9. **Seed cost.** On stub sessions of 1 to 2 KB, listing 320 sessions took 0.35 s. Exporting each
   took 64 ms through the service, 241 ms with `--standalone`, and 0.9 ms over HTTP from one private
   server that was up in 0.15 s. A real session's export grows with its size, and `funes index`
   dominates a seed. So cost alone does not keep the seed out of `setup add`. The version check and
   the 1.x conversion put it in the worker.
10. **Oldest 2.x.** 2.2.0, the oldest 2.x with a release binary, ran the probe as 2.7.0 did: the
    same `ctx`, transform, events, `session.get`, worker, export shapes and private server. By
    source, every route and API the design uses exists from 2.1.0, and 2.0.0 lacks the export route
    and `serve --stdio`. 2.0.x and 2.1.x have no release binaries. 2.2.0 differs in its
    `opencode run`, which starts the service, reads stdin when it is not a terminal, and quotes an
    argument that holds a space.
11. **Windows.** Open: not run.
12. **Code Mode.** What funes adds to each request and what opencode stores are in
    [Code Mode](#code-mode). Not run: tokens and steps on a real model, and how often real sessions
    run opencode's own tools through `execute`. Code Mode stays on, opencode's default, without
    them.

Item 11 comes before Commit 4.

## Implementation sequence

Development uses fixup commits, as usual.

1. `feat(opencode): convert an exported session into turns`: `convert.mjs`, fixtures from real
   exports (trimmed and secret-scanned), and the turns they must make.
2. `feat(opencode): index and publish from a detached worker`: `scripts/funes-index.mjs`,
   `funes-bin.mjs` and the ledger, tested against a fake `opencode` and a fake `funes`.
3. `feat(opencode): add the plugin`: `plugin.js`, tested through opencode's loader.
4. `feat(opencode): install and remove`: `setup`, `setup.ps1`, `manifest.json`, the README, and the
   CI matrices.
5. `docs: list opencode among the maintained integrations`: the repo README, and a line in
   COMMUNITY.md on moving from a community bundle (`funes remove opencode`, then
   `funes add opencode`).

Then the tag `opencode-v1.0.0`, which lists it in the catalog.

## Tests

- **Converter:** real exported sessions and the turns they must make, byte for byte, as every
  bundle's converter test does. The expected file passes `funes index --check` once, by hand. A
  rerun on the same export makes the same file, and a run after a revert keeps every earlier `seq`.
- **Worker:** against a fake `opencode` whose `serve --stdio` serves exports and listings from
  fixtures, and a fake `funes`. It checks the calls each mode makes, the hourly push, the locks, the
  version check, that the server's stdin is closed, and that `BUN_BE_BUN` never reaches the server.
- **Plugin:** through opencode's loader, never by calling `setup` directly, which is how 0x7067's
  empty `setup` went unnoticed. A pinned opencode and the stub model run real turns with two
  Locations live, then the spool and the fake funes are checked: one worker per turn. CI downloads
  that opencode for this test only, which makes this the one bundle suite that runs its agent.
  `opencode run` gets its stdin from `/dev/null`, which 2.2.0 reads otherwise.
- **Setup:** `add` and `remove` against a fake `opencode` in a scratch home. opencode's config is
  byte-identical before and after. A foreign `funes.js` or `funes.ts` stops `add`. `remove` leaves
  none of the bundle's files outside `~/.funes`.
- **Windows:** `run.ps1`, for `setup.ps1`, the worker and the plugin's entry.

## Definition of done

- On macOS, Linux and Windows, with opencode 2.7.0 and `funes add opencode --from ./opencode`:
  - a new opencode session has `funes` in its Code Mode catalog, and a recall answers
  - the history is in the memory once the seed's index has run
  - a finished turn is in the local memory after one worker run
  - with a memory bound, a Location's start and its cleanup push, and so does a turn once the last
    push is an hour old
  - `funes remove opencode` leaves opencode's config as it was, and none of the bundle's files
    outside `~/.funes`
- The plugin's test also passes on opencode 2.2.0, the floor `setup` checks.
- Every suite passes in CI, on Linux and on Windows.
- Nothing is required on the machine but opencode, funes, and the shells `setup` and `setup.ps1`
  run in.

## Out of scope

- opencode 1.x.
- A funes skill.
- The content of attached files.
- `setup sessions`, until funes releases contract 2.
