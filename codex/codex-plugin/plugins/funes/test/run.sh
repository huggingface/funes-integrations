#!/bin/sh
# The converter's acceptance test: a real Codex rollout, trimmed and secret-scanned, and the turns
# file it must produce. `expected.funes.jsonl` is what funes's own Codex parser emitted while it had
# one, so a change here that moves a chunk id re-keys sessions users already hold.
#
#   sh <plugin>/test/run.sh
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT INT TERM

"$HERE/../convert" "$HERE/session.jsonl" "$out/got.funes.jsonl"
if ! diff -u "$HERE/expected.funes.jsonl" "$out/got.funes.jsonl"; then
    echo "codex converter: output changed — see the diff above" >&2
    exit 1
fi
if [ "$out/got.funes.jsonl" -nt "$HERE/session.jsonl" ] || [ "$out/got.funes.jsonl" -ot "$HERE/session.jsonl" ]; then
    echo "codex converter: the turns file does not carry the rollout's own time" >&2
    exit 1
fi

# Objects keyed `__type` in a tool's output and a record: every turn kept, keys in their order.
# convert.ps1, whose JSON reader takes that key for a type to make, checks itself against the same
# turns.
"$HERE/../convert" "$HERE/reserved.jsonl" "$out/reserved.funes.jsonl"
if ! diff -u "$HERE/reserved.funes.jsonl" "$out/reserved.funes.jsonl"; then
    echo "codex converter: a __type key changed the turns — see the diff above" >&2
    exit 1
fi

# The first four turns were captured with Codex 0.169.0, a Stop hook and a local mock model server.
# Paths and session metadata are normalized. Later turns cover multiple hooks and user messages
# that quote or mix hook text. Two turn_context lines name a model each, and what the model writes
# names the model of the last one before it.
cat >"$out/want" <<'EOF'
0 user
1 assistant model-a
2 system
3 assistant model-b
4 system
5 user
6 user
EOF
"$HERE/../convert" "$HERE/attribution.jsonl" | jq -r '"\(.seq) \(.role)\(if .model then " " + .model else "" end)"' >"$out/got"
if ! diff -u "$out/want" "$out/got"; then
    echo "codex converter: a turn has the wrong role or model, see the diff above" >&2
    exit 1
fi
echo "codex converter: ok"
