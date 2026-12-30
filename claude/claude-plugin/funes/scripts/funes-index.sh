#!/bin/sh
# Claude Code's hooks. Stop and SubagentStop index the turn just completed. With a memory bound,
# SessionStart and SessionEnd publish (`--publish`), and so does a turn once the last push is
# `PUSH_EVERY` minutes old.
#
#   funes-index.sh [--publish]                       the hook: start the worker and return
#   funes-index.sh --worker <payload> [--publish]    the worker: convert, index, push
#
# No locking: `funes` serializes local-memory writes itself. A run that loses the lock exits
# non-zero, is logged, and the next turn re-sweeps the same content: indexing is idempotent.
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
LOG="$HERE/funes-sync.log"
# Written by `setup add`: the directory funes drains for this agent.
SPOOL=$(cat "$HERE/spool" 2>/dev/null || true)
HARNESS=claude
# How old the last push gets, in minutes, before a turn pushes too. A push compacts the remote once
# enough rows sit unindexed there, so many small pushes compact it more often than a few large ones.
PUSH_EVERY=60

RECORDS=$HERE
. "$HERE/common.sh"

log() { printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$*" >>"$LOG"; }

# A program by name, on PATH or else in the directories installers use: a hook can run with a
# minimal PATH (launched from an IDE).
find_bin() {
    command -v "$1" 2>/dev/null && return 0
    for d in "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin "$HOME/go/bin" /usr/bin /bin; do
        [ -x "$d/$1" ] && {
            printf '%s\n' "$d/$1"
            return 0
        }
    done
    return 1
}

# The transcript the payload `$2` names: on SubagentStop the sub-agent's own
# (`agent_transcript_path`), else the session's (`transcript_path`). SubagentStop also fires for
# Claude Code's internal summarizer calls, whose transcript is never written
# (https://github.com/anthropics/claude-code/issues/91910).
named_transcript() {
    agent_src=$("$1" -r '.agent_transcript_path // empty' "$2" 2>/dev/null || true)
    session_src=$("$1" -r '.transcript_path // empty' "$2" 2>/dev/null || true)
    printf '%s\n' "${agent_src:-$session_src}"
}

# Whether the payload `$2` is a sub-agent's stop.
subagent_stop() { [ "$("$1" -r '.hook_event_name // empty' "$2" 2>/dev/null)" = SubagentStop ]; }

# Convert one transcript into the spool, under its file stem:
#   <projects>/<dir>/<session id>.jsonl                       ->  <spool>/<session id>.funes.jsonl
#   <projects>/<dir>/<session id>/subagents/agent-<id>.jsonl  ->  <spool>/agent-<id>.funes.jsonl
# Fails when the converter does. A missing transcript has nothing to convert.
convert_one() {
    jq=$1
    src=$2
    [ -n "$src" ] && [ -r "$src" ] || return 0
    stem=${src##*/}
    stem=${stem%.jsonl}
    if PATH="$(dirname "$jq"):$PATH" "$HERE/../convert" --indexed "$HERE/indexed" "$src" "$SPOOL/$stem.funes.jsonl" 2>>"$LOG"; then
        log "convert: $stem"
    else
        log "convert: FAILED for $src"
        return 1
    fi
}

# Convert the transcripts written since the `converted` mark, but `$2`: the sessions whose hook
# never fired (untrusted, timed out, a host that died mid-turn) and the sub-agents whose
# SubagentStop funes did not see. Before the first mark, the sweep starts from the `spool` record,
# which `setup add` writes before it converts the history. A failed conversion drops the stamp `$3`.
convert_stale() {
    jq=$1
    named=$2
    stamp=$3
    since=$MARK
    [ -e "$since" ] || since="$HERE/spool"
    transcripts "$since" | while IFS= read -r src; do
        [ "$src" = "$named" ] || convert_one "$jq" "$src" || rm -f "$stamp"
    done
}

# Name funes, this agent and its version (when known) in funes's Hub requests: hf-hub appends
# HF_HUB_USER_AGENT_ORIGIN to its User-Agent. An origin already set is kept in front.
tag_hub_requests() {
    origin="funes; agent/$HARNESS${1:+; agent_version/$1}"
    export HF_HUB_USER_AGENT_ORIGIN="${HF_HUB_USER_AGENT_ORIGIN:+$HF_HUB_USER_AGENT_ORIGIN; }$origin"
}

# The Claude Code version that wrote a transcript: every record carries it, so its last lines
# settle it.
agent_version() {
    [ -n "$2" ] && [ -r "$2" ] || return 0
    tail -n 20 "$2" | "$1" -rR 'fromjson? | .version // empty | strings' 2>/dev/null | tail -n 1
}

# The memory this host is bound to, empty for the local memory. `setup add` records it, and
# `funes bind` runs `setup add` again.
bound_memory() { head -n 1 "$HERE/memory" 2>/dev/null | tr -d '[:space:]'; }

# Push what the local memory holds to the memory `$1`. A first push to a memory this index shares
# no chunks with is refused off a terminal. funes does it once, interactively, when it binds the
# memory.
push() {
    log "push: start ($1)"
    "$funes" push "$1" >>"$LOG" 2>&1
    rc=$?
    case "$rc" in
    0) log "push: ok" ;;
    2) log "push: WARN — secrets held back; run \`funes scrub\`, then it publishes next run" ;;
    *) log "push: FAILED (exit $rc)" ;;
    esac
}

# A turn: index, then push to the bound memory once the last push is `PUSH_EVERY` minutes old, as a
# session can end without SessionEnd firing (a conversation switched away, a window closed, a host
# disconnected).
# - No push after a failed index: it would miss this turn.
# - The `pushed` stamp is taken whatever the push's outcome, so a failed push waits too.
# - Two runs may both push: funes lets one through.
turn() {
    # Don't spawn funes when another memory operation already holds the store lock. The index runs
    # on every Stop and SubagentStop, and it loads the binary and sweeps the spool *before* it tries
    # for the lock, so a run that loses pays the whole cost and returns nothing. On a host with ten
    # concurrent Claude Code sessions and their sub-agents, 387 of 477 runs in one day (81%) ended
    # "another funes memory operation is in progress" (exit 75), while the one winner ran twelve
    # minutes at ~190% CPU.
    #
    # Skipping is safe for the reason this file already notes at the top: indexing is idempotent and
    # re-sweeps, so the next turn picks up whatever this one skipped, and the conversion into the
    # spool has happened either way. Probing the store lock rather than a private one means every
    # holder counts, including a session boundary's publish and an mcp server's write.
    STORE_LOCK=${FUNES_STORE_LOCK:-${FUNES_HOME:-$HOME/.funes}/memory/store.lock}
    if command -v flock >/dev/null 2>&1 && [ -e "$STORE_LOCK" ]; then
        if ! flock -n "$STORE_LOCK" -c true 2>/dev/null; then
            log "index[$HARNESS]: skipped, memory is busy (idempotent; the next turn re-sweeps)"
            return
        fi
    fi
    log "index[$HARNESS]: start"
    if "$funes" index --harness "$HARNESS" >>"$LOG" 2>&1; then
        log "index[$HARNESS]: ok"
    else
        log "index[$HARNESS]: FAILED (exit $?)"
        return
    fi
    memory=$(bound_memory)
    if [ -n "$memory" ] && [ -z "$(find "$HERE/pushed" -mmin -"$PUSH_EVERY" 2>/dev/null)" ]; then
        : >"$HERE/pushed"
        push "$memory"
    fi
}

# A session boundary: index, retrying while a turn's worker holds the memory lock, then push to the
# bound memory. A push after a failed index misses the last turns, so it leaves the `pushed` stamp
# alone, and the next turn that indexes pushes them.
boundary() {
    indexed=
    for attempt in 1 2 3 4 5; do
        if "$funes" index --harness "$HARNESS" >>"$LOG" 2>&1; then
            log "index[$HARNESS]: ok (before push)"
            indexed=1
            break
        fi
        log "index[$HARNESS]: busy or failed, retry $attempt"
        sleep 2
    done
    memory=$(bound_memory)
    if [ -z "$memory" ]; then
        log "push: skipped (no memory bound)"
        return
    fi
    [ -z "$indexed" ] || : >"$HERE/pushed"
    push "$memory"
}

# The worker: convert the transcript the payload `$1` names and the stale ones, then index and push,
# as a turn or, with `--publish` as `$2`, as a boundary. It takes the payload's file with it.
#
# A sub-agent's stop converts the sub-agent's transcript alone. Its session's transcript changes
# while the sub-agents run, so a sweep at each of their stops would convert it whole each time. The
# session's own Stop converts it, and its sweep takes the rest: other sessions, and the turns Claude
# Code writes to a sub-agent's transcript after its stop.
worker() {
    payload=$1
    mode=${2:-}
    stamp="$MARK.$$"
    trap 'rm -f "$payload" "$stamp"' EXIT
    funes=$(find_bin funes || true)
    if [ -z "$funes" ] || [ ! -x "$funes" ]; then
        log "index ABORT: funes not found; skipping."
        return
    fi
    jq=$(find_bin jq || true)
    if [ -z "$jq" ] || [ ! -x "$jq" ]; then
        log "convert ABORT: jq not found; the session was not captured."
        return
    fi
    if [ -z "$SPOOL" ]; then
        log "convert ABORT: no spool recorded; re-run \`funes add claude\`."
        return
    fi
    named=$(named_transcript "$jq" "$payload")
    tag_hub_requests "$(agent_version "$jq" "$named")"
    if subagent_stop "$jq" "$payload"; then
        convert_one "$jq" "$named"
    else
        : >"$stamp"
        convert_one "$jq" "$named" || rm -f "$stamp"
        convert_stale "$jq" "$named" "$stamp"
        [ ! -e "$stamp" ] || mv -f "$stamp" "$MARK"
    fi
    if [ "$mode" = --publish ]; then boundary; else turn; fi
}

# The hook: copy the payload into a file, start the worker on it and return, so a turn never waits
# on the conversion or the embedder. The payload carries the last assistant message, which can
# outgrow what a kernel lets an argument hold. nohup detaches the worker on macOS and Linux alike.
# The worker and its funes get an empty standard input (given a terminal, funes asks and waits).
start_worker() {
    payload=$(mktemp "${TMPDIR:-/tmp}/funes-payload.XXXXXX") || {
        log "index ABORT: no temporary file for the payload"
        return
    }
    cat >"$payload"
    nohup sh "$0" --worker "$payload" "${1:-}" >/dev/null 2>&1 </dev/null &
}

# Entry point: `--worker <payload> [--publish]` runs the worker, anything else is the hook.
if [ "${1:-}" = --worker ]; then
    worker "${2:-}" "${3:-}"
else
    start_worker "${1:-}"
fi
exit 0
