#!/usr/bin/env bash
# Codex SessionStart hook: sync knowledge, catch-up summaries, inject context.
#
# Codex passes hook context as JSON on stdin:
#   { "session_id": "...", "cwd": "...", "transcript_path": "...", ... }
#
# Codex injects model-visible hook context from
# hookSpecificOutput.additionalContext, not from systemMessage.

EPISODIC_ROOT="${EPISODIC_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
export EPISODIC_ROOT

# Skip if not installed.
[[ -f "$EPISODIC_ROOT/bin/episodic-archive" ]] || exit 0

source "$EPISODIC_ROOT/lib/config.sh"

HOOK_INPUT=$(cat)
export CODEX_SESSION_ID
CODEX_SESSION_ID=$(echo "$HOOK_INPUT" | jq -r '.session_id // empty' 2>/dev/null)
export CODEX_TRANSCRIPT_PATH
CODEX_TRANSCRIPT_PATH=$(echo "$HOOK_INPUT" | jq -r '.transcript_path // empty' 2>/dev/null)
export CWD
CWD=$(echo "$HOOK_INPUT" | jq -r '.cwd // empty' 2>/dev/null)

CWD_BASENAME=$(basename "${CWD:-unknown}")
episodic_log "INFO" "Codex SessionStart hook started [$CWD_BASENAME] (session=$CODEX_SESSION_ID)"

# Pull latest knowledge repo (background, non-blocking).
if [[ -f "$EPISODIC_ROOT/bin/episodic-knowledge-sync" ]]; then
    "$EPISODIC_ROOT/bin/episodic-knowledge-sync" pull &>/dev/null &
fi

# Catch-up pending summaries and index knowledge in the background.
"$EPISODIC_ROOT/bin/episodic-archive" --catch-up &>/dev/null &

if [[ -f "$EPISODIC_ROOT/bin/episodic-index" ]]; then
    "$EPISODIC_ROOT/bin/episodic-index" --all &>/dev/null &
fi

if [[ -f "$EPISODIC_ROOT/bin/episodic-context" ]]; then
    context=$("$EPISODIC_ROOT/bin/episodic-context" 2>/dev/null || true)
    if [[ -n "$context" ]]; then
        jq -n --arg context "$context" '{
            hookSpecificOutput: {
                hookEventName: "SessionStart",
                additionalContext: $context
            }
        }'
    fi
fi

episodic_log "INFO" "Codex SessionStart hook dispatched [$CWD_BASENAME] (session=$CODEX_SESSION_ID)"
