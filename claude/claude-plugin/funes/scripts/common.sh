# Listing Claude Code's transcripts, and the `converted` mark kept beside this script. Sourced with
# RECORDS set to this script's directory: it sets MARK and PROJECTS, and defines `transcripts`.

# The `converted` mark: every transcript written before its time is converted. A run stamps
# `converted.<pid>` before it reads a transcript, and its stamp becomes the mark only when every
# conversion went through. A transcript newer than the stamp, as one written while the run reads, is
# read again by a later run.
MARK="$RECORDS/converted"

# Where Claude Code keeps its transcripts: under its config directory, which `CLAUDE_CONFIG_DIR`
# moves.
PROJECTS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"

# The transcripts under PROJECTS, one a line, those written after the file `$1` and no later than the
# file `$2` when they are given. A sub-agent's transcript nests under its session's directory. The
# journal a workflow keeps beside its sub-agents holds no turn and is left out.
transcripts() {
    find "$PROJECTS" -type f -name '*.jsonl' ! -name journal.jsonl \
        ${1:+-newer "$1"} ${2:+! -newer "$2"} 2>/dev/null
}
