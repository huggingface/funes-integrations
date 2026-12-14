#!/bin/sh
# `setup add` registers the bundle with pi as an extension and leaves the memory in the file
# index.ts reads; `setup remove` unregisters it, a pre-registry install with it. Run as funes runs
# it: from the bundle's place in the registry, with the contract's environment, against a `pi` that
# only records what it is asked.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BUNDLE=$(CDPATH= cd -- "$HERE/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
fail() {
    echo "pi setup: $*" >&2
    exit 1
}

export HOME="$tmp/home"
mkdir -p "$HOME/.funes/agents" "$tmp/bin"
cat >"$tmp/bin/pi" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$FUNES_TEST_CLI_LOG"
FAKE
chmod +x "$tmp/bin/pi"
# The JS runtime the seed converts with, found before PATH is cut down to the fakes.
node=$(command -v node) || fail "no node to seed with"
export PATH="$tmp/bin:/usr/bin:/bin"
export FUNES_TEST_CLI_LOG="$tmp/cli.log"
export FUNES_BIN=funes FUNES_HOME="$HOME/.funes" FUNES_AGENT_ID=pi
unset PI_CODING_AGENT_DIR PI_CODING_AGENT_SESSION_DIR
# A session pi already wrote — the converter's fixture — for the seed to find, and the JS runtime
# the seed converts it with, on PATH by way of a shim so it can be taken away.
sessions="$HOME/.pi/agent/sessions"
mkdir -p "$sessions/--Users-me-repo--"
cp "$BUNDLE/test/session.jsonl" "$sessions/--Users-me-repo--/session.jsonl"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$node" >"$tmp/bin/node"
chmod +x "$tmp/bin/node"

cp -R "$BUNDLE" "$HOME/.funes/agents/pi"
dir="$HOME/.funes/agents/pi"
setup="$dir/setup"

# A funes older than the turns the converter writes refuses every one of them, so add stops before
# it touches anything. From 1.15.0 on, a build from source included, it goes ahead: the adds below
# run under one.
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
[ ! -e "$FUNES_TEST_CLI_LOG" ] && [ ! -e "$FUNES_HOME/spool" ] && [ ! -e "$dir/memory" ] ||
    fail "add touched something under funes 1.14.0"
# The same funes off PATH, where its installer puts it and the extension finds it.
mkdir -p "$HOME/.local/bin"
mv "$tmp/bin/funes" "$HOME/.local/bin/funes"
if FUNES_TEST_VERSION=1.14.0 "$setup" add acme/kb >"$tmp/add.out" 2>&1; then
    fail "add went ahead under funes 1.14.0 in ~/.local/bin"
fi
grep -q "funes 1.14.0 is too old" "$tmp/add.out" || fail "add did not say why it stopped: $(cat "$tmp/add.out")"
mv "$HOME/.local/bin/funes" "$tmp/bin/funes"
export FUNES_TEST_VERSION=1.15.0+dev

"$setup" add acme/kb >"$tmp/add.out"
grep -q "installed funes into pi" "$tmp/add.out" || fail "add did not report: $(cat "$tmp/add.out")"
[ -f "$dir/index.ts" ] || fail "the extension itself is missing"
[ "$(cat "$dir/memory")" = acme/kb ] || fail "no memory file for index.ts"
[ "$(cat "$dir/spool")" = "$FUNES_HOME/spool/pi" ] || fail "the spool is not recorded"
[ "$(cat "$dir/sessions")" = "$sessions" ] || fail "the sessions root is not recorded"
[ -f "$FUNES_HOME/spool/pi/session.funes.jsonl" ] || fail "the history was not seeded"
[ -x "$setup" ] || fail "setup is not executable"
[ -f "$dir/scripts/funes-index.mjs" ] || fail "the automation worker is missing"
# The version gate, then the registration.
expected="--version
install $dir"
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$expected" ] || fail "pi was asked:
$(cat "$FUNES_TEST_CLI_LOG")"

# Re-running binds the local memory: the file index.ts reads is gone, not left stale. And with no
# JS runtime to seed with, the history is left for the extension to convert at its next start.
rm "$tmp/bin/node" "$FUNES_HOME/spool/pi/session.funes.jsonl"
"$setup" add >/dev/null 2>"$tmp/add.err"
[ ! -e "$dir/memory" ] || fail "the memory file was left stale"
grep -q "no JS runtime" "$tmp/add.err" || fail "the seed did not say it was left pending: $(cat "$tmp/add.err")"
[ "$(cat "$dir/seed-pending")" = "$sessions" ] || fail "the history was not left for the extension"
# Deno, as the only JS runtime, runs a script only given `run` and the permissions it needs.
printf '#!/bin/sh\n[ "$1 $2" = "run --allow-all" ] || exit 1\nshift 2\nexec "%s" "$@"\n' "$node" >"$tmp/bin/deno"
chmod +x "$tmp/bin/deno"
"$setup" add >/dev/null || fail "add failed to seed with deno"
[ -f "$FUNES_HOME/spool/pi/session.funes.jsonl" ] && [ ! -e "$dir/seed-pending" ] || fail "deno did not seed the history"
rm "$tmp/bin/deno"

: >"$dir/scripts/pushed"
: >"$FUNES_TEST_CLI_LOG"
"$setup" remove >/dev/null
[ ! -e "$dir/spool" ] || fail "the spool record stays"
[ ! -e "$dir/sessions" ] && [ ! -e "$dir/seed-pending" ] || fail "the records stay"
[ ! -e "$dir/scripts/pushed" ] || fail "the last push's stamp stays"
[ ! -e "$FUNES_HOME/spool/pi" ] || fail "the spool stays"
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "remove $dir" ] || fail "pi was asked:
$(cat "$FUNES_TEST_CLI_LOG")"
# Already absent remains a successful no-op.
"$setup" remove >/dev/null

# With no `pi` on PATH, a pre-registry install still goes, and the rest is spelled out.
legacy="$HOME/.funes/integrations/pi"
mkdir -p "$legacy"
printf extension >"$legacy/index.ts"
PATH=/usr/bin:/bin "$setup" remove >"$tmp/remove.out"
grep -q "remove the registration manually" "$tmp/remove.out" || fail "no manual step: $(cat "$tmp/remove.out")"
[ ! -e "$legacy" ] || fail "the pre-registry install stays without pi"
echo "pi setup: ok"
