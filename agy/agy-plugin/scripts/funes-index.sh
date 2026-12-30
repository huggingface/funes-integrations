#!/bin/sh
# agy's hooks. Stop indexes the turn just completed. With a memory bound, SessionStart publishes
# (`--publish`), and so does a turn once the last push is `PUSH_EVERY` minutes old.
#
#   funes-index.sh [--publish]                       the hook: start the worker and return
#   funes-index.sh --worker <payload> [--publish]    the worker: convert, index, push
#
# No locking: `funes` serializes local-memory writes itself. A run that loses the lock exits
# non-zero, is logged, and the next turn re-sweeps the same content: indexing is idempotent.
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# Written by `setup add`: the directory funes drains for this agent.
SPOOL=$(cat "$HERE/spool" 2>/dev/null || true)
HARNESS=agy
# How old the last push gets, in minutes, before a turn pushes too. A push compacts the remote once
# enough rows sit unindexed there, so many small pushes compact it more often than a few large ones.
PUSH_EVERY=60

. "$HERE/common.sh"

LOG="$DATA/funes-sync.log"
mkdir -p "$DATA"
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

# The transcript the payload `$2` names: the full one, `transcript_full.jsonl`, also when the payload
# names the compact copy beside it, whose long outputs agy cuts short.
named_transcript() {
    path=$("$1" -r '.transcriptPath // empty' "$2" 2>/dev/null || true)
    case "$path" in
    */.system_generated/logs/transcript_full.jsonl) printf '%s\n' "$path" ;;
    */.system_generated/logs/transcript.jsonl) printf '%s\n' "${path%.jsonl}_full.jsonl" ;;
    esac
}

# The working directory the payload `$2` names: `cwd`, else the first of `workspacePaths` when a
# surface or event omits `cwd`.
payload_cwd() {
    "$1" -r '([.cwd, (.workspacePaths | arrays | .[0])] | map(strings | select(length > 0)) | .[0]) // empty' "$2" 2>/dev/null || true
}

# Keep the working directory `$2` Antigravity names for the session `$1`: its transcript records
# none, and a later run may convert it, from the hook of another session.
remember_cwd() {
    [ -n "$1" ] && [ -n "$2" ] || return 0
    mkdir -p "$DATA/cwds"
    printf '%s\n' "$2" >"$DATA/cwds/$1"
}

# Convert one transcript into the spool, under its session, in the working directory kept for it:
#   <brain>/<id>/.system_generated/logs/transcript_full.jsonl  ->  <spool>/<id>.funes.jsonl
# Fails when the converter does. A missing transcript has nothing to convert.
convert_one() {
    jq=$1
    src=$2
    [ -n "$src" ] && [ -r "$src" ] || return 0
    sid=$(session_of "$src")
    cwd=$(head -n 1 "$DATA/cwds/$sid" 2>/dev/null || true)
    if PATH="$(dirname "$jq"):$PATH" "$HERE/../convert" --session-id "$sid" --cwd "$cwd" "$src" "$SPOOL/$sid.funes.jsonl" 2>>"$LOG"; then
        log "convert: $sid"
    else
        log "convert: FAILED for $src"
        return 1
    fi
}

# Convert the transcripts written since the `converted` mark, but `$2`: the sessions whose hook
# never fired (a timeout, a host that died mid-turn). Before the first mark, the sweep starts from the
# `spool` record, which `setup add` writes before it converts the history. A failed conversion drops
# the stamp `$3`.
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

# The version of agy, which writes none into its transcripts.
agent_version() {
    agy=$(find_bin agy) || return 0
    "$agy" --version 2>/dev/null | sed -n 's/^[^0-9]*\([0-9][0-9.]*\).*/\1/p' | head -n 1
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

# A turn: index, then push to the bound memory once the last push is `PUSH_EVERY` minutes old. agy
# has no hook at the end of a session, and the next one may never start on this host.
# - No push after a failed index: it would miss this turn.
# - The `pushed` stamp is taken whatever the push's outcome, so a failed push waits too.
# - Two runs may both push: funes lets one through.
turn() {
    log "index[$HARNESS]: start"
    if "$funes" index --harness "$HARNESS" >>"$LOG" 2>&1; then
        log "index[$HARNESS]: ok"
    else
        log "index[$HARNESS]: FAILED (exit $?)"
        return
    fi
    memory=$(bound_memory)
    if [ -n "$memory" ] && [ -z "$(find "$DATA/pushed" -mmin -"$PUSH_EVERY" 2>/dev/null)" ]; then
        : >"$DATA/pushed"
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
    [ -z "$indexed" ] || : >"$DATA/pushed"
    push "$memory"
}

# The worker: convert the transcript the payload `$1` names and the stale ones, then index and push,
# as a turn or, with `--publish` as `$2`, as a boundary. It takes the payload's file with it.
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
        log "convert ABORT: no spool recorded; re-run \`funes add agy\`."
        return
    fi
    named=$(named_transcript "$jq" "$payload")
    [ -z "$named" ] || remember_cwd "$(session_of "$named")" "$(payload_cwd "$jq" "$payload")"
    tag_hub_requests "$(agent_version)"
    : >"$stamp"
    if [ -n "$named" ]; then
        convert_one "$jq" "$named" || rm -f "$stamp"
    else
        log "convert: the payload named no transcript"
    fi
    convert_stale "$jq" "$named" "$stamp"
    [ ! -e "$stamp" ] || mv -f "$stamp" "$MARK"
    if [ "$mode" = --publish ]; then boundary; else turn; fi
}

# The hook: copy the payload into a file, start the worker on it and return, so a turn never waits
# on the conversion or the embedder: agy runs its hooks in line with the turn. The payload carries
# the human's last message, which can outgrow what a kernel lets an argument hold. Ignore SIGHUP in
# a subshell so the worker detaches on macOS and Linux alike, including over SSH. The worker and its
# funes get an empty standard input (given a
# terminal, funes asks and waits).
start_worker() {
    payload=$(mktemp "${TMPDIR:-/tmp}/funes-payload.XXXXXX") || {
        log "index ABORT: no temporary file for the payload"
        return
    }
    cat >"$payload"
    (trap '' HUP; exec sh "$0" --worker "$payload" "${1:-}") >/dev/null 2>&1 </dev/null &
}

# Entry point: `--worker <payload> [--publish]` runs the worker, anything else is the hook, which
# answers agy with an empty JSON object: nothing to block, nothing to add.
if [ "${1:-}" = --worker ]; then
    worker "${2:-}" "${3:-}"
else
    start_worker "${1:-}"
    echo '{}'
fi
exit 0
