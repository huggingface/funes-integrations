# Listing Claude Code's transcripts, and the `converted` mark kept beside this script. Sourced with
# RECORDS set to this script's directory: it sets MARK and PROJECTS, and defines `transcripts`.

# The `converted` mark: every transcript written before its time is converted. A run stamps
# `converted.<pid>` before it reads a transcript, and its stamp becomes the mark only when every
# conversion went through. A transcript written while the run reads is newer than the stamp, so the
# next run converts it.
MARK="$RECORDS/converted"

# Where Claude Code keeps its transcripts: under its config directory, which `CLAUDE_CONFIG_DIR`
# moves.
PROJECTS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"

# The transcripts under PROJECTS, one a line, those written after the file `$1` when it is given. A
# sub-agent's transcript nests under its session's directory. The journal a workflow keeps beside
# its sub-agents holds no turn and is left out.
transcripts() {
    if [ -n "${1:-}" ]; then
        find "$PROJECTS" -type f -name '*.jsonl' ! -name journal.jsonl -newer "$1" 2>/dev/null
    else
        find "$PROJECTS" -type f -name '*.jsonl' ! -name journal.jsonl 2>/dev/null
    fi
}
