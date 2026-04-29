#!/usr/bin/env bash
# Codex Stop hook: checkpoint session + push knowledge changes.
# No API calls here; full summaries happen on a later SessionStart catch-up.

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
episodic_log "INFO" "Codex Stop hook started [$CWD_BASENAME] (session=$CODEX_SESSION_ID)"

"$EPISODIC_ROOT/bin/episodic-archive" --current --no-summary &>/dev/null || true

if [[ -f "$EPISODIC_ROOT/bin/episodic-knowledge-sync" ]]; then
    "$EPISODIC_ROOT/bin/episodic-knowledge-sync" push &>/dev/null &
fi

episodic_log "INFO" "Codex Stop hook finished [$CWD_BASENAME] (session=$CODEX_SESSION_ID)"
