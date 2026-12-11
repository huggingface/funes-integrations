#!/bin/sh
# The converter's acceptance test: a real Claude Code transcript, trimmed and secret-scanned, and
# the turns file it must produce. `expected.funes.jsonl` is what funes's own Claude parser emitted
# while it had one, so a change here that moves a chunk id re-keys sessions users already hold. It
# differs from that output in three ways that move no id: the tool output says `tool` where the
# parser said `user`, the reply names its model and the tool output whether it failed, and the last
# two turns are messages typed while Claude was working, which the parser dropped.
#
#   sh <plugin>/test/run.sh
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT INT TERM

"$HERE/../convert" "$HERE/session.jsonl" "$out/got.funes.jsonl"
if ! diff -u "$HERE/expected.funes.jsonl" "$out/got.funes.jsonl"; then
    echo "claude converter: output changed — see the diff above" >&2
    exit 1
fi
if [ "$out/got.funes.jsonl" -nt "$HERE/session.jsonl" ] || [ "$out/got.funes.jsonl" -ot "$HERE/session.jsonl" ]; then
    echo "claude converter: the turns file does not carry the transcript's own time" >&2
    exit 1
fi

# Objects keyed `__type` in a call's input, a tool's result and a record: every turn kept, keys in
# their order. convert.ps1, whose JSON reader takes that key for a type to make, checks itself
# against the same turns.
"$HERE/../convert" "$HERE/reserved.jsonl" "$out/reserved.funes.jsonl"
if ! diff -u "$HERE/reserved.funes.jsonl" "$out/reserved.funes.jsonl"; then
    echo "claude converter: a __type key changed the turns — see the diff above" >&2
    exit 1
fi

# The numbering of a session the memory already holds, from its row in `--indexed`. In
# `queued.jsonl`, q1 and q2 were typed while Claude was working, and a2 and a3 are one reply written
# as two lines with one stamp.
all="u1 a1 q1 a2 a3 u2 q2 a4"
without="u1 a1 a2 a3 u2 a4"
check() {
    printf '%s\n' "$1" >"$out/rows"
    got=$("$HERE/../convert" --indexed "$out/rows" "$HERE/queued.jsonl" | jq -r .turn_uuid | paste -s -d ' ' -)
    if [ "$got" != "$2" ]; then
        echo "claude converter: with the row \"$1\", the turns are $got, not $2" >&2
        exit 1
    fi
}
# Not held.
check "other 2026-10-01T10:00:10.000Z 4" "$all"
# Held without q1 up to u2, or with it.
check "queued 2026-10-01T10:01:00.000Z 5" "$without"
check "queued 2026-10-01T10:01:00.000Z 6" "$all"
# Held up to a1, before either: the two counts agree.
check "queued 2026-10-01T10:00:05.000Z 2" "$all"
# Up to a3 without q1, or up to a2 with it: read as held without.
check "queued 2026-10-01T10:00:10.000Z 4" "$without"
# No stamp to compare (funes before 1.9.0), or one neither count matches.
check "queued" "$without"
check "queued 2026-10-01T10:00:00.000Z 2" "$without"

# Who wrote each line of `attribution.jsonl`, one line of every kind Claude Code writes, each named
# by its uuid.
cat >"$out/want" <<'EOF'
prompt user text
ask assistant tool_use:AskUserQuestion
answer user text
ask-again assistant tool_use:AskUserQuestion
dismissed tool tool_result:AskUserQuestion
call assistant tool_use:Bash
output tool tool_result:Bash
interrupt system text
nudge system text
notification system text
peer system text
recap system text
placeholder system text
api-error system text
reply assistant text
old-prompt user text
EOF
"$HERE/../convert" "$HERE/attribution.jsonl" \
    | jq -r '[.turn_uuid, .role, (.blocks | map(.block_type + (if .tool_name then ":" + .tool_name else "" end)) | join(","))] | join(" ")' \
    >"$out/got"
if ! diff -u "$out/want" "$out/got"; then
    echo "claude converter: a turn has the wrong role or block type, see the diff above" >&2
    exit 1
fi

# The turns of `attribution.jsonl` that name a model or say whether a call failed. A reply Claude
# Code wrote in place of the model names the model `<synthetic>`, which is no model.
cat >"$out/want" <<'EOF'
ask claude-opus-5-5
ask-again claude-opus-5-5
dismissed true
call claude-opus-5-5
reply claude-opus-5-5
EOF
"$HERE/../convert" "$HERE/attribution.jsonl" \
    | jq -r '[.turn_uuid, (.model // empty), (.blocks[] | select(has("is_error")) | .is_error | tostring)]
             | select(length > 1) | join(" ")' \
    >"$out/got"
if ! diff -u "$out/want" "$out/got"; then
    echo "claude converter: a turn has the wrong model or failure, see the diff above" >&2
    exit 1
fi
echo "claude converter: ok"
