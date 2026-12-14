#!/bin/sh
# `setup add` installs the plugin carrying the skill and the hooks, leaves the memory in a file
# beside its script, registers the MCP server with Codex, and clears an install from before the
# plugin; `setup remove` takes the registrations back and prunes funes's entries out of a hooks file
# the user's own share. Run as funes runs it: from the bundle's place in the registry, with the
# contract's environment, against a `codex` that only records what it is asked.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BUNDLE=$(CDPATH= cd -- "$HERE/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
fail() {
    echo "codex setup: $*" >&2
    exit 1
}

export HOME="$tmp/home"
mkdir -p "$HOME/.funes/agents" "$tmp/bin"
cat >"$tmp/bin/codex" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$FUNES_TEST_CLI_LOG"
FAKE
chmod +x "$tmp/bin/codex"
export PATH="$tmp/bin:/usr/bin:/bin"
export FUNES_TEST_CLI_LOG="$tmp/cli.log"
export FUNES_BIN=funes FUNES_HOME="$HOME/.funes" FUNES_AGENT_ID=codex
# Codex answers for its own home; the default lands in the fake one.
unset CODEX_HOME

cp -R "$BUNDLE" "$HOME/.funes/agents/codex"
setup="$HOME/.funes/agents/codex/setup"
marketplace="$HOME/.funes/agents/codex/codex-plugin"
plugin="$marketplace/plugins/funes"
hooks="$plugin/hooks.json"
run_script='sh "${PLUGIN_ROOT}/scripts/funes-index.sh"'
codex_dir="$HOME/.codex"
data="$codex_dir/plugins/data/funes-huggingface"

# A rollout Codex already wrote — the converter's fixture — for the seed to find. 40 records it makes
# no turn of follow the line that names the session, so the rollout runs longer than the lines the
# seed reads to find its last turn.
tree="$codex_dir/sessions/2026/09/25"
mkdir -p "$tree"
fixture="$BUNDLE/codex-plugin/plugins/funes/test/session.jsonl"
{
    head -n 1 "$fixture"
    i=0
    while [ $i -lt 40 ]; do
        echo '{"type":"event_msg","payload":{"type":"token_count"}}'
        i=$((i + 1))
    done
    tail -n +2 "$fixture"
} >"$tree/rollout-seed.jsonl"
# What an install before the plugin left: hook entries funes wrote in Codex's own file, the scripts
# they ran, and a skill in Codex's tree and in the shared one an earlier install used.
mkdir -p "$codex_dir/hooks" "$codex_dir/skills/funes" "$HOME/.agents/skills/funes"
cat >"$codex_dir/hooks.json" <<'PRE'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"bash \"/old/funes-index.sh\" \"codex\""}]}]}}
PRE
printf old >"$codex_dir/hooks/funes-index.sh"
printf old >"$codex_dir/hooks/funes-sync.log"
printf stale >"$codex_dir/skills/funes/SKILL.md"
printf stale >"$HOME/.agents/skills/funes/SKILL.md"
# A mark a hook of this bundle published before the add ran, with no rows of a walk beside it: no
# mark is trusted until a walk has read every rollout.
mkdir -p "$data"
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
grep -q "installed funes into Codex" "$tmp/add.out" || fail "add did not report: $(cat "$tmp/add.out")"
[ -f "$marketplace/.agents/plugins/marketplace.json" ] || fail "no marketplace manifest"
[ -f "$plugin/.codex-plugin/plugin.json" ] || fail "no plugin manifest"
# The skill Codex lists before loading any tool rides in the plugin.
grep -q "name: funes" "$plugin/skills/funes/SKILL.md" || fail "no skill in the plugin"
[ -x "$plugin/scripts/funes-index.sh" ] || fail "the hook script is not executable"
[ "$(jq -r '.hooks.Stop[0].hooks[0].command' "$hooks")" = "$run_script" ] || fail "Stop: $(cat "$hooks")"
[ "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$hooks")" = "$run_script --publish" ] || fail "SessionStart: $(cat "$hooks")"
[ "$(jq -r '.hooks.SessionEnd[0].hooks[0].command' "$hooks")" = "$run_script --publish" ] || fail "SessionEnd: $(cat "$hooks")"
if grep -q acme/kb "$hooks"; then fail "the memory is in the hook command"; fi
[ "$(cat "$plugin/scripts/memory")" = acme/kb ] || fail "no memory file"
[ "$(cat "$plugin/scripts/spool")" = "$FUNES_HOME/spool/codex" ] || fail "the spool is not recorded"
[ -f "$FUNES_HOME/spool/codex/rollout-seed.funes.jsonl" ] || fail "the history was not seeded"
mark="$data/converted"
[ -f "$mark" ] || fail "the walk left no mark"
# Trusting the hooks pins a hash of the plugin's contents, so the walk leaves nothing in the plugin
# beyond what the hooks read.
[ "$(ls "$plugin/scripts" | tr '\n' ' ')" = "common.ps1 common.sh funes-index.ps1 funes-index.sh memory spool " ] || fail "the walk wrote beside the scripts: $(ls "$plugin/scripts")"
# The pre-plugin install is gone: funes wrote every hook in that file, so the file goes with the
# scripts its entries ran, and both skill copies with it.
[ ! -e "$codex_dir/hooks.json" ] || fail "the pre-plugin hook entries stay"
[ ! -e "$codex_dir/hooks" ] || fail "the pre-plugin scripts stay"
[ ! -e "$codex_dir/skills/funes" ] || fail "Codex's own skill copy stays"
[ ! -e "$HOME/.agents" ] || fail "the shared tree's skill copy stays"
expected="plugin marketplace add $marketplace
plugin add funes@huggingface
mcp add funes --env HF_HUB_USER_AGENT_ORIGIN=funes; agent/codex -- funes mcp acme/kb"
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$expected" ] || fail "codex was asked:
$(cat "$FUNES_TEST_CLI_LOG")"

# A re-run reads the rollouts written since the mark alone, and converts each unless its last turn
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
# The rollout names its session on its first line, so the id is not the file's stem.
turns="$BUNDLE/codex-plugin/plugins/funes/test/expected.funes.jsonl"
id=$(tail -n 1 "$turns" | jq -r .session_id)
first=$(head -n 1 "$turns" | jq -r .ts)
last=$(tail -n 1 "$turns" | jq -r .ts)
# The listing, most recent first: another session, then, on the page the first one's trailer names,
# the fixture's, ending on $1.
listing() {
    cat >"$FUNES_TEST_PAGES/0" <<EOF
[2026-10-01T09:00:00.000Z → 2026-10-01T09:30:00.000Z] codex /Users/me/other 4 turns other
  another ask
---
1 of 2 sessions — 1 older: continue with --offset 1, or narrow with --repo/--since/--until
EOF
    cat >"$FUNES_TEST_PAGES/1" <<EOF
[$first → $1] codex /Users/me/repo 7 turns $id
  the ask it opened with
---
1 of 2 sessions — the oldest match reached
EOF
}
seeded="$FUNES_HOME/spool/codex/rollout-seed.funes.jsonl"
older="$FUNES_HOME/spool/codex/rollout-older.funes.jsonl"
# The mark from a walk a while ago: the fixture's rollout was written since, and a copy of it no
# listing names before.
age_mark() { touch -t 202601010000 "$mark"; }
cp "$tree/rollout-seed.jsonl" "$tree/rollout-older.jsonl"
touch -t 202512310000 "$tree/rollout-older.jsonl"
touch "$tree/rollout-seed.jsonl"
rm "$seeded"
listing "$last"
age_mark
"$setup" add acme/kb >/dev/null
[ ! -e "$older" ] || fail "a rollout older than the mark was read"
[ ! -e "$seeded" ] || fail "a rollout whose last turn is indexed was converted again"
# The rows stay in the data directory, for the next walk.
[ "$(cat "$data/indexed")" = "other 2026-10-01T09:30:00.000Z
$id $last" ] || fail "the memory's rows were not kept: $(cat "$data/indexed")"
listing "$first"
age_mark
"$setup" add acme/kb >/dev/null
[ -f "$seeded" ] || fail "a rollout that grew since its last indexed turn was not converted"

# A session the memory held at the last run and holds no more, as after a rebuild: every rollout is
# read, the mark notwithstanding.
forgetful() {
    cat >"$FUNES_TEST_PAGES/0" <<EOF
[2026-10-01T09:00:00.000Z → 2026-10-01T09:30:00.000Z] codex /Users/me/other 4 turns other
  another ask
---
1 sessions
EOF
}
forgetful
age_mark
"$setup" add acme/kb >/dev/null
[ -f "$older" ] || fail "a session gone from the memory left the rollouts older than the mark unread"

# A conversion that fails leaves the mark where it was, and no stamp behind.
printf '{}\n' >"$tree/rollout-unreadable.jsonl"
chmod 0 "$tree/rollout-unreadable.jsonl"
touch -t 202601020000 "$tmp/then"
listing "$last"
age_mark
"$setup" add acme/kb >/dev/null 2>&1
[ ! "$mark" -nt "$tmp/then" ] || fail "a failed conversion moved the mark"
[ -z "$(find "$data" -name 'converted.*')" ] || fail "the walk left its stamp behind"
rm -f "$tree/rollout-unreadable.jsonl"

# Remove, with a pre-plugin install that shares Codex's hooks file with a hook of the user's and
# still publishes to a memory: funes's entries go — the publishing one with them — and the user's
# stay, in a file written on one line, the way an editor or a tool may leave it.
mkdir -p "$codex_dir/hooks"
cat >"$codex_dir/hooks.json" <<'PRE'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"make lint"}]},{"hooks":[{"type":"command","command":"bash \"/old/funes-index.sh\" \"codex\""}]}],"SessionEnd":[{"hooks":[{"type":"command","command":"bash \"/old/funes-push.sh\" \"acme/old\" \"codex\""}]}]}}
PRE
printf owned >"$codex_dir/hooks/funes-index.sh"
printf owned >"$codex_dir/hooks/funes-push.sh"
printf keep >"$codex_dir/hooks/user-hook.sh"
: >"$FUNES_TEST_CLI_LOG"
# Run where PLUGIN_DATA names another plugin's data directory, as Codex names it to that plugin's
# hooks: that directory is not funes's to remove.
mkdir -p "$tmp/other-plugin-data"
printf theirs >"$tmp/other-plugin-data/keep"
PLUGIN_DATA="$tmp/other-plugin-data" "$setup" remove >/dev/null 2>"$tmp/remove.err"
[ -e "$tmp/other-plugin-data/keep" ] || fail "another plugin's data directory was removed"
jq -e '.hooks.Stop | length == 1' "$codex_dir/hooks.json" >/dev/null || fail "funes's Stop group stays: $(cat "$codex_dir/hooks.json")"
[ "$(jq -r '.hooks.Stop[0].hooks[0].command' "$codex_dir/hooks.json")" = "make lint" ] || fail "the user's hook went"
jq -e '.hooks | has("SessionEnd") | not' "$codex_dir/hooks.json" >/dev/null || fail "still publishes: $(cat "$codex_dir/hooks.json")"
[ ! -e "$codex_dir/hooks/funes-index.sh" ] || fail "funes's script stays"
[ ! -e "$codex_dir/hooks/funes-push.sh" ] || fail "funes's push script stays"
[ -f "$codex_dir/hooks/user-hook.sh" ] || fail "the user's script went"
if grep -q "delete the groups" "$tmp/remove.err"; then fail "asked the user to prune by hand"; fi
[ ! -e "$FUNES_HOME/spool/codex" ] || fail "the spool stays"
[ ! -e "$data" ] || fail "the plugin's data directory stays"
expected="mcp remove funes
plugin remove funes@huggingface
plugin marketplace remove huggingface"
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$expected" ] || fail "codex was asked:
$(cat "$FUNES_TEST_CLI_LOG")"
# Already absent remains a successful no-op.
"$setup" remove >/dev/null
echo "codex setup: ok"
