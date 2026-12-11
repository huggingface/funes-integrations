#!/bin/sh
# `setup add` installs the plugin carrying the skill and the hooks, leaves the memory in a file
# beside its script, and registers the MCP server with agy. `setup remove` takes them back. Run as
# funes runs it: from the bundle's place in the registry, with the contract's environment, against an
# `agy` that only records what it is asked.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BUNDLE=$(CDPATH= cd -- "$HERE/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
fail() {
    echo "agy setup: $*" >&2
    exit 1
}

export HOME="$tmp/home"
mkdir -p "$HOME/.funes/agents" "$tmp/bin"
# agy as setup drives it: it records what it is asked, and, as agy does, removing an MCP server it
# does not hold fails, while uninstalling a plugin it does not hold succeeds.
cat >"$tmp/bin/agy" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$FUNES_TEST_CLI_LOG"
case "$1 $2" in
"plugin "*)
    [ ! -e "$FUNES_TEST_CLI_LOG.no-plugin" ] || {
        echo 'Error: unknown command "plugin"' >&2
        exit 1
    }
    if [ "$2" = install ] && [ -e "$FUNES_TEST_CLI_LOG.fail-install" ]; then
        echo "Error: failed to copy plugin" >&2
        exit 1
    fi
    ;;
"mcp add") : >"$FUNES_TEST_CLI_LOG.mcp" ;;
"mcp remove")
    if [ ! -e "$FUNES_TEST_CLI_LOG.mcp" ]; then
        echo "Error: MCP server \"$3\" not found" >&2
        exit 1
    fi
    rm "$FUNES_TEST_CLI_LOG.mcp"
    ;;
esac
FAKE
chmod +x "$tmp/bin/agy"
export PATH="$tmp/bin:/usr/bin:/bin"
export FUNES_TEST_CLI_LOG="$tmp/cli.log"
export FUNES_BIN=funes FUNES_HOME="$HOME/.funes" FUNES_AGENT_ID=agy

cp -R "$BUNDLE" "$HOME/.funes/agents/agy"
setup="$HOME/.funes/agents/agy/setup"
plugin="$HOME/.funes/agents/agy/agy-plugin"
hooks="$plugin/hooks.json"
run_script='sh ./scripts/funes-index.sh'
agy_dir="$HOME/.gemini/antigravity-cli"
data="$agy_dir/plugin_data/funes"

# A conversation agy already had, for the seed to find: the converter's fixture after 40 steps, so
# the transcript runs longer than the lines the seed reads to find its last turn.
logs="$agy_dir/brain/conv-seed/.system_generated/logs"
mkdir -p "$logs"
fixture="$BUNDLE/agy-plugin/test/session.jsonl"
{
    i=0
    while [ $i -lt 40 ]; do
        printf '{"step_index":%d,"source":"SYSTEM","type":"ERROR_MESSAGE","status":"DONE","error":"API error (attempt %d)","created_at":"2026-12-02T10:40:00Z"}\n' $i $((i + 1))
        i=$((i + 1))
    done
    jq -c '.step_index += 40' "$fixture"
} >"$logs/transcript_full.jsonl"
transcript="$logs/transcript_full.jsonl"
# Its compact copy, which agy keeps beside it: the walk reads the full one.
head -n 1 "$transcript" >"$logs/transcript.jsonl"
# The working directory a hook of an earlier install was handed for it.
mkdir -p "$data/cwds"
printf '/work/app\n' >"$data/cwds/conv-seed"
# A mark a hook published before the add ran, with no rows of a walk beside it: no mark is trusted
# until a walk has read every transcript.
: >"$data/converted"

# A funes older than the turns the converter writes refuses every one of them, so add stops before
# it touches anything. From 1.15.0 on, a build from source included, it goes ahead: the first add
# below runs under one, which lists no sessions.
cat >"$tmp/bin/funes" <<'FAKE'
#!/bin/sh
[ "$*" = --version ] || exit 1
echo "funes $FUNES_TEST_VERSION"
FAKE
chmod +x "$tmp/bin/funes"
if FUNES_TEST_VERSION=1.14.0 "$setup" add acme/kb >"$tmp/add.out" 2>&1; then
    fail "add went ahead under funes 1.14.0"
fi
grep -q "funes 1.14.0 is too old" "$tmp/add.out" || fail "add did not say why it stopped: $(cat "$tmp/add.out")"
[ ! -e "$FUNES_TEST_CLI_LOG" ] && [ ! -e "$FUNES_HOME/spool" ] || fail "add touched something under funes 1.14.0"
export FUNES_TEST_VERSION=1.15.0+dev

"$setup" add acme/kb >"$tmp/add.out"
grep -q "installed funes into Antigravity" "$tmp/add.out" || fail "add did not report: $(cat "$tmp/add.out")"
[ -f "$plugin/plugin.json" ] || fail "no plugin manifest"
grep -q "name: funes" "$plugin/skills/funes/SKILL.md" || fail "no skill in the plugin"
[ -x "$plugin/scripts/funes-index.sh" ] || fail "the hook script is not executable"
[ "$(jq -r '.funes.Stop[0].command' "$hooks")" = "$run_script" ] || fail "Stop: $(cat "$hooks")"
[ "$(jq -r '.funes.SessionStart[0].command' "$hooks")" = "$run_script --publish" ] || fail "SessionStart: $(cat "$hooks")"
if grep -q acme/kb "$hooks"; then fail "the memory is in the hook command"; fi
[ "$(cat "$plugin/scripts/memory")" = acme/kb ] || fail "no memory file"
[ "$(cat "$plugin/scripts/spool")" = "$FUNES_HOME/spool/agy" ] || fail "the spool is not recorded"
seeded="$FUNES_HOME/spool/agy/conv-seed.funes.jsonl"
[ "$(ls "$FUNES_HOME/spool/agy")" = conv-seed.funes.jsonl ] || fail "the history was seeded as: $(ls "$FUNES_HOME/spool/agy")"
[ "$(wc -l <"$seeded")" -eq 54 ] || fail "the seed read the compact copy: $(wc -l <"$seeded") turns"
[ "$(jq -r .cwd "$seeded" | sort -u)" = /work/app ] || fail "the seed lost the session's working directory"
mark="$data/converted"
[ -f "$mark" ] || fail "the walk left no mark"
# agy runs a copy of the plugin, which a reinstall replaces, so the walk leaves nothing in the plugin
# beyond what the hooks read.
[ "$(ls "$plugin/scripts" | tr '\n' ' ')" = "common.ps1 common.sh funes-index.ps1 funes-index.sh memory spool " ] || fail "the walk wrote beside the scripts: $(ls "$plugin/scripts")"
expected="plugin install $plugin
mcp add --env HF_HUB_USER_AGENT_ORIGIN=funes; agent/agy funes -- funes mcp acme/kb"
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$expected" ] || fail "agy was asked:
$(cat "$FUNES_TEST_CLI_LOG")"

# A re-run reads the transcripts written since the mark alone, and converts each unless its last turn
# is one the local memory holds. With no `funes` to ask, as above, everything was converted.
cat >"$tmp/bin/funes" <<'FAKE'
#!/bin/sh
# `funes sessions` on the local memory, a page per offset: the file under $FUNES_TEST_PAGES named
# after it.
[ "$1 $2 $3" = "sessions --memory local" ] || exit 1
offset=0
while [ $# -gt 0 ]; do
    [ "$1" != --offset ] || offset=$2
    shift
done
exec cat "$FUNES_TEST_PAGES/$offset"
FAKE
chmod +x "$tmp/bin/funes"
export FUNES_TEST_PAGES="$tmp/pages"
mkdir -p "$FUNES_TEST_PAGES"
first=$(head -n 1 "$seeded" | jq -r .ts)
last=$(tail -n 1 "$seeded" | jq -r .ts)
# The listing, most recent first: another session, then, on the page the first one's trailer names,
# the seeded one's, ending on $1.
listing() {
    cat >"$FUNES_TEST_PAGES/0" <<EOF
[2026-10-01T09:00:00Z → 2026-10-01T09:30:00Z] agy /Users/me/other 4 turns other
  another ask
---
1 of 2 sessions — 1 older: continue with --offset 1, or narrow with --repo/--since/--until
EOF
    cat >"$FUNES_TEST_PAGES/1" <<EOF
[$first → $1] agy huggingface/funes-integrations 54 turns conv-seed
  I would like to add a funes integration bundle for agy
---
1 of 2 sessions — the oldest match reached
EOF
}
# The mark from a walk a while ago: the seeded transcript was written since, and a copy of it no
# listing names before.
older="$FUNES_HOME/spool/agy/conv-older.funes.jsonl"
age_mark() { touch -t 202601010000 "$mark"; }
mkdir -p "$agy_dir/brain/conv-older/.system_generated/logs"
cp "$transcript" "$agy_dir/brain/conv-older/.system_generated/logs/transcript_full.jsonl"
touch -t 202512310000 "$agy_dir/brain/conv-older/.system_generated/logs/transcript_full.jsonl"
touch "$transcript"
rm "$seeded"
listing "$last"
age_mark
"$setup" add acme/kb >/dev/null
[ ! -e "$older" ] || fail "a transcript older than the mark was read"
[ ! -e "$seeded" ] || fail "a transcript whose last turn is indexed was converted again"
# The rows stay in the data directory, for the next walk.
[ "$(cat "$data/indexed")" = "other 2026-10-01T09:30:00Z
conv-seed $last" ] || fail "the memory's rows were not kept: $(cat "$data/indexed")"
listing "$first"
age_mark
"$setup" add acme/kb >/dev/null
[ -f "$seeded" ] || fail "a transcript that grew since its last indexed turn was not converted"

# A session the memory held at the last run and holds no more, as after a rebuild: every transcript
# is read, the mark notwithstanding.
cat >"$FUNES_TEST_PAGES/0" <<EOF
[2026-10-01T09:00:00Z → 2026-10-01T09:30:00Z] agy /Users/me/other 4 turns other
  another ask
---
1 sessions
EOF
age_mark
"$setup" add acme/kb >/dev/null
[ -f "$older" ] || fail "a session gone from the memory left the transcripts older than the mark unread"

# A conversion that fails leaves the mark where it was, and no stamp behind.
unreadable="$agy_dir/brain/conv-unreadable/.system_generated/logs"
mkdir -p "$unreadable"
printf '{}\n' >"$unreadable/transcript_full.jsonl"
chmod 0 "$unreadable/transcript_full.jsonl"
touch -t 202601020000 "$tmp/then"
listing "$last"
age_mark
"$setup" add acme/kb >/dev/null 2>&1
[ ! "$mark" -nt "$tmp/then" ] || fail "a failed conversion moved the mark"
[ -z "$(find "$data" -name 'converted.*')" ] || fail "the walk left its stamp behind"
rm -rf "$agy_dir/brain/conv-unreadable"

# Bound to the local memory: no memory file, and no hook publishes. Conversations written in the
# desktop app (`antigravity`) and IDE (`antigravity-ide`) are seeded alongside the CLI's.
for pair in "antigravity conv-app" "antigravity-ide conv-ide"; do
    surface=${pair% *}
    sid=${pair#* }
    surface_logs="$HOME/.gemini/$surface/brain/$sid/.system_generated/logs"
    mkdir -p "$surface_logs"
    cat "$fixture" >"$surface_logs/transcript_full.jsonl"
done
age_mark
"$setup" add >/dev/null
[ -f "$FUNES_HOME/spool/agy/conv-app.funes.jsonl" ] || fail "the desktop app's transcript was not seeded"
[ -f "$FUNES_HOME/spool/agy/conv-ide.funes.jsonl" ] || fail "the IDE's transcript was not seeded"
[ ! -e "$plugin/scripts/memory" ] || fail "the memory file was left stale"
jq -e '.funes | has("SessionStart") | not' "$hooks" >/dev/null || fail "a local install publishes: $(cat "$hooks")"

# Remove takes the registrations back, the spool and every surface's `plugin_data/funes` directory
# with them, and never the memory. Run where PLUGIN_DATA names another plugin's data directory, as
# agy names it to that plugin's hooks: that directory is not funes's to remove.
mkdir -p "$HOME/.funes/memory/chunks.lance" "$tmp/other-plugin-data" \
    "$HOME/.gemini/antigravity/plugin_data/funes" "$HOME/.gemini/antigravity-ide/plugin_data/funes"
printf memory >"$HOME/.funes/memory/chunks.lance/keep"
printf theirs >"$tmp/other-plugin-data/keep"
printf app >"$HOME/.gemini/antigravity/plugin_data/funes/keep"
printf ide >"$HOME/.gemini/antigravity-ide/plugin_data/funes/keep"
: >"$FUNES_TEST_CLI_LOG"
PLUGIN_DATA="$tmp/other-plugin-data" "$setup" remove >/dev/null
[ -e "$tmp/other-plugin-data/keep" ] || fail "another plugin's data directory was removed"
[ ! -e "$FUNES_HOME/spool/agy" ] || fail "the spool stays"
[ ! -e "$data" ] || fail "the CLI plugin data directory stays"
[ ! -e "$HOME/.gemini/antigravity/plugin_data/funes" ] || fail "the desktop app's plugin data directory stays"
[ ! -e "$HOME/.gemini/antigravity-ide/plugin_data/funes" ] || fail "the IDE's plugin data directory stays"
[ ! -e "$plugin/scripts/spool" ] || fail "the spool record stays"
[ "$(cat "$HOME/.funes/memory/chunks.lance/keep")" = memory ] || fail "the memory was touched"
expected="mcp remove funes
plugin uninstall funes"
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$expected" ] || fail "agy was asked:
$(cat "$FUNES_TEST_CLI_LOG")"
# Already absent remains a successful no-op.
"$setup" remove >/dev/null || fail "a second remove failed"

# An `agy` too old for `agy plugin` asks for an upgrade; a failed `agy plugin install` on a current
# `agy` keeps `agy`'s own error without claiming `agy` needs upgrading. Neither registers recall.
: >"$FUNES_TEST_CLI_LOG.no-plugin"
: >"$FUNES_TEST_CLI_LOG"
if "$setup" add >"$tmp/err.out" 2>&1; then fail "an agy without plugins succeeded"; fi
rm "$FUNES_TEST_CLI_LOG.no-plugin"
grep -q "upgrade the Antigravity CLI" "$tmp/err.out" || fail "an agy without plugins did not ask for an upgrade: $(cat "$tmp/err.out")"
if grep -q "mcp add" "$FUNES_TEST_CLI_LOG"; then fail "recall was registered after plugin install failed"; fi

: >"$FUNES_TEST_CLI_LOG.fail-install"
: >"$FUNES_TEST_CLI_LOG"
if "$setup" add >"$tmp/err.out" 2>&1; then fail "a failed plugin install succeeded"; fi
rm "$FUNES_TEST_CLI_LOG.fail-install"
grep -q "failed to copy plugin" "$tmp/err.out" || fail "agy's own error was lost: $(cat "$tmp/err.out")"
if grep -q "upgrade the Antigravity CLI" "$tmp/err.out"; then fail "a current agy was told to upgrade: $(cat "$tmp/err.out")"; fi
if grep -q "mcp add" "$FUNES_TEST_CLI_LOG"; then fail "recall was registered after a failed plugin install"; fi
"$setup" remove >/dev/null

# Without agy on PATH, the plugin is still prepared, and the commands to register it are printed.
rm "$tmp/bin/agy"
"$setup" add acme/kb >"$tmp/manual.out"
grep -qF "agy plugin install $plugin" "$tmp/manual.out" || fail "no manual install step: $(cat "$tmp/manual.out")"
grep -qF "agy mcp add --env 'HF_HUB_USER_AGENT_ORIGIN=funes; agent/agy' funes -- funes mcp acme/kb" "$tmp/manual.out" ||
    fail "no manual registration: $(cat "$tmp/manual.out")"
"$setup" remove >"$tmp/manual.out"
grep -qF "agy plugin uninstall funes" "$tmp/manual.out" || fail "no manual removal: $(cat "$tmp/manual.out")"
echo "agy setup: ok"
