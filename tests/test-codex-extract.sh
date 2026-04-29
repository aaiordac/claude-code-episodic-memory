#!/usr/bin/env bash
# Test: Codex rollout extraction and metadata auto-detection
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FIXTURE="$SCRIPT_DIR/fixtures/codex-session.jsonl"

export EPISODIC_DB="/tmp/episodic-codex-extract-$$.db"
export EPISODIC_LOG="/tmp/episodic-codex-extract-$$.log"

source "$SCRIPT_DIR/../lib/extract.sh"

cleanup() {
    rm -f "$EPISODIC_DB" "$EPISODIC_LOG"
}
trap cleanup EXIT

PASS=0
FAIL=0

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        echo "  ✓ $desc"
        PASS=$((PASS + 1))
    else
        echo "  ✗ $desc: expected '$expected', got '$actual'"
        FAIL=$((FAIL + 1))
    fi
}

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if grep -Fq "$needle" <<< "$haystack"; then
        echo "  ✓ $desc"
        PASS=$((PASS + 1))
    else
        echo "  ✗ $desc: missing '$needle'"
        FAIL=$((FAIL + 1))
    fi
}

assert_not_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if grep -Fq "$needle" <<< "$haystack"; then
        echo "  ✗ $desc: unexpected '$needle'"
        FAIL=$((FAIL + 1))
    else
        echo "  ✓ $desc"
        PASS=$((PASS + 1))
    fi
}

echo "=== Test: Codex extraction ==="

source_type=$(episodic_detect_source "$FIXTURE")
assert_eq "Detects Codex source" "codex" "$source_type"

metadata=$(episodic_extract_metadata "$FIXTURE")
assert_eq "Session id from session_meta" "codex-session-001" "$(echo "$metadata" | jq -r '.session_id')"
assert_eq "CWD from session_meta" "/home/user/codex-project" "$(echo "$metadata" | jq -r '.cwd')"
assert_eq "First prompt from real user event" "build codex support" "$(echo "$metadata" | jq -r '.first_prompt')"
assert_eq "Total message count tracks rollout length" "9" "$(echo "$metadata" | jq -r '.message_count')"
assert_eq "User message count" "1" "$(echo "$metadata" | jq -r '.user_message_count')"
assert_eq "Assistant message count" "2" "$(echo "$metadata" | jq -r '.assistant_message_count')"

transcript=$(episodic_extract "$FIXTURE")
assert_contains "Extracts user message" "USER: build codex support" "$transcript"
assert_contains "Extracts assistant message" "ASSISTANT[final_answer]: Codex support is ready." "$transcript"
assert_contains "Extracts tool call" "TOOL_CALL: exec_command" "$transcript"
assert_contains "Extracts tool output" "TOOL_RESULT: session_meta and event_msg records found" "$transcript"
assert_not_contains "Skips developer bootstrap" "developer bootstrap should not be extracted" "$transcript"
assert_not_contains "Skips AGENTS bootstrap" "AGENTS.md bootstrap should not be first prompt" "$transcript"
assert_not_contains "Skips encrypted reasoning" "ignore this" "$transcript"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
