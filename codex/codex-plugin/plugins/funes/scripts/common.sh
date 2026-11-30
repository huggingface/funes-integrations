# Listing Codex's rollouts, the plugin's data directory, and the `converted` mark. Sourced: it sets
# CODEX_DIR, DATA, MARK and SESSIONS, and defines `rollouts`.

# Codex's home: `CODEX_HOME`, else .codex under the user's home.
CODEX_DIR="${CODEX_HOME:-$HOME/.codex}"

# Where Codex keeps the plugin's data, `<plugin>-<marketplace>` under its home. What the hooks write
# (their log, the `converted` mark, the `pushed` stamp) and the memory's rows go there, never into
# the plugin: trusting the hooks pins a hash of the whole plugin, checked before each run, so a file
# written into it voids the trust at the first turn. Codex names the directory to a hook as
# PLUGIN_DATA, which is not read here: outside this plugin's hooks it names another plugin's.
DATA="$CODEX_DIR/plugins/data/funes-huggingface"

# The `converted` mark: every rollout written before its time is converted. A run stamps
# `converted.<pid>` before it reads a rollout, and its stamp becomes the mark only when every
# conversion went through. A rollout written while the run reads is newer than the stamp, so the
# next run converts it.
MARK="$DATA/converted"

# Where Codex keeps its rollouts.
SESSIONS="$CODEX_DIR/sessions"

# The rollouts under SESSIONS, one a line, those written after the file `$1` when it is given.
rollouts() {
    if [ -n "${1:-}" ]; then
        find "$SESSIONS" -type f -name 'rollout-*.jsonl' -newer "$1" 2>/dev/null
    else
        find "$SESSIONS" -type f -name 'rollout-*.jsonl' 2>/dev/null
    fi
}
