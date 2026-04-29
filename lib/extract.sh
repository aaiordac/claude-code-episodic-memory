#!/usr/bin/env bash
# episodic-memory: JSONL message extraction and filtering

_EPISODIC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_EPISODIC_LIB_DIR/config.sh"

episodic_detect_source() {
    local jsonl_path="$1"

    # Codex rollout files start with a session_meta item and store conversation
    # records under response_item/event_msg. Claude Code transcripts use
    # top-level user/assistant message records instead.
    if head -n 20 "$jsonl_path" 2>/dev/null | jq -e 'select(.type == "session_meta")' >/dev/null 2>&1; then
        echo "codex"
    else
        echo "claude"
    fi
}

# Extract relevant messages from a Claude Code JSONL session file.
episodic_extract_claude() {
    local jsonl_path="$1"
    local max_chars="${2:-$EPISODIC_MAX_EXTRACT_CHARS}"

    if [[ ! -f "$jsonl_path" ]]; then
        echo "ERROR: File not found: $jsonl_path" >&2
        return 1
    fi

    # Extract user and assistant messages, skip progress/snapshot/system
    # Write to temp file to avoid SIGPIPE issues with large outputs
    local tmpfile
    tmpfile=$(mktemp)
    trap "rm -f '$tmpfile'" RETURN

    jq -r '
        select(.type == "user" or .type == "assistant") |
        if .type == "user" then
            "USER: " + (
                if (.message.content | type) == "string" then
                    .message.content
                elif (.message.content | type) == "array" then
                    [.message.content[] |
                        if type == "string" then .
                        elif .type == "text" then .text
                        elif .type == "tool_result" then
                            "tool_result: " + (if (.content | type) == "string" then .content else (.content // "" | tostring) end)
                        else ""
                        end
                    ] | join(" ")
                elif .data != null then
                    if (.data | type) == "string" then .data
                    else (.data | tostring)
                    end
                else
                    ""
                end
            )
        elif .type == "assistant" then
            "ASSISTANT: " + (
                if .message.content == null then ""
                elif (.message.content | type) == "string" then
                    .message.content
                elif (.message.content | type) == "array" then
                    [.message.content[] |
                        if .type == "text" then .text
                        elif .type == "tool_use" then
                            "tool:" + .name + "(" + (.input | tostring | .[0:200]) + ")"
                        elif .type == "thinking" then ""
                        else ""
                        end
                    ] | map(select(. != "")) | join(" ")
                else ""
                end
            )
        else ""
        end
    ' "$jsonl_path" > "$tmpfile" 2>/dev/null || true

    # Output (truncation is handled by the caller — summarize.sh caps at 50K)
    if [[ -f "$tmpfile" && -s "$tmpfile" ]]; then
        cat "$tmpfile"
    fi
}

# Extract relevant messages from a Codex rollout JSONL session file.
episodic_extract_codex() {
    local jsonl_path="$1"
    local max_chars="${2:-$EPISODIC_MAX_EXTRACT_CHARS}"

    if [[ ! -f "$jsonl_path" ]]; then
        echo "ERROR: File not found: $jsonl_path" >&2
        return 1
    fi

    local tmpfile
    tmpfile=$(mktemp)
    trap "rm -f '$tmpfile'" RETURN

    jq -r '
        def content_text:
            if . == null then ""
            elif type == "string" then .
            elif type == "array" then
                [.[] |
                    if type == "string" then .
                    elif .type == "input_text" or .type == "output_text" or .type == "text" then
                        (.text // "")
                    elif .type == "tool_use" then
                        "tool:" + (.name // "unknown") + "(" + ((.input // {}) | tostring | .[0:200]) + ")"
                    else empty
                    end
                ] | map(select(. != "")) | join(" ")
            else tostring
            end;

        if .type == "event_msg" and .payload.type == "user_message" then
            "USER: " + (.payload.message // "")
        elif .type == "response_item" and .payload.type == "message" and .payload.role == "assistant" then
            "ASSISTANT" + (if .payload.phase then "[" + .payload.phase + "]" else "" end) + ": " + (.payload.content | content_text)
        elif .type == "response_item" and .payload.type == "function_call" then
            "TOOL_CALL: " + (.payload.name // "unknown") + "(" + ((.payload.arguments // "") | tostring | .[0:500]) + ")"
        elif .type == "response_item" and .payload.type == "function_call_output" then
            "TOOL_RESULT: " + ((.payload.output // "") | tostring | .[0:500])
        else empty
        end
    ' "$jsonl_path" > "$tmpfile" 2>/dev/null || true

    if [[ -f "$tmpfile" && -s "$tmpfile" ]]; then
        cat "$tmpfile"
    fi
}

# Extract relevant messages from a JSONL session file.
# Auto-detects Claude Code transcripts and Codex rollout transcripts.
episodic_extract() {
    local jsonl_path="$1"
    local max_chars="${2:-$EPISODIC_MAX_EXTRACT_CHARS}"

    case "$(episodic_detect_source "$jsonl_path")" in
        codex) episodic_extract_codex "$jsonl_path" "$max_chars" ;;
        *) episodic_extract_claude "$jsonl_path" "$max_chars" ;;
    esac
}

# Extract metadata from a Claude Code JSONL session file.
episodic_extract_metadata_claude() {
    local jsonl_path="$1"

    if [[ ! -f "$jsonl_path" ]]; then
        echo "ERROR: File not found: $jsonl_path" >&2
        return 1
    fi

    jq -s -r '
        # Count message types
        (map(select(.type == "user")) | length) as $user_count |
        (map(select(.type == "assistant")) | length) as $assistant_count |
        length as $total |

        # Get session ID from first message that has one
        (map(select(.sessionId != null)) | first // {} | .sessionId // "unknown") as $session_id |

        # Get git branch
        (map(select(.gitBranch != null)) | first // {} | .gitBranch // "") as $git_branch |

        # Get first user message as first_prompt
        (map(select(.type == "user")) | first // {} |
            if .message.content != null then
                if (.message.content | type) == "string" then .message.content
                elif (.message.content | type) == "array" then
                    [.message.content[] |
                        if type == "string" then .
                        elif .type == "text" then .text
                        else ""
                        end
                    ] | join(" ")
                else ""
                end
            elif .data != null then
                if (.data | type) == "string" then .data
                else ""
                end
            else ""
            end
        ) as $first_prompt |

        # Get timestamps
        (map(select(.timestamp != null)) | sort_by(.timestamp) | first // {} | .timestamp // "") as $created |
        (map(select(.timestamp != null)) | sort_by(.timestamp) | last // {} | .timestamp // "") as $modified |

        {
            session_id: $session_id,
            first_prompt: ($first_prompt | .[0:500]),
            message_count: $total,
            user_message_count: $user_count,
            assistant_message_count: $assistant_count,
            git_branch: $git_branch,
            cwd: "",
            created_at: $created,
            modified_at: $modified
        }
    ' "$jsonl_path" 2>/dev/null
}

# Extract metadata from a Codex rollout JSONL session file.
episodic_extract_metadata_codex() {
    local jsonl_path="$1"

    if [[ ! -f "$jsonl_path" ]]; then
        echo "ERROR: File not found: $jsonl_path" >&2
        return 1
    fi

    jq -s -r '
        (map(select(.type == "session_meta")) | first // {} | .payload // {}) as $meta |
        (map(select(.type == "event_msg" and .payload.type == "user_message")) | length) as $user_count |
        (map(select(.type == "response_item" and .payload.type == "message" and .payload.role == "assistant")) | length) as $assistant_count |
        length as $total |
        (map(select(.type == "event_msg" and .payload.type == "user_message")) | first // {} | .payload.message // "") as $first_prompt |
        (map(select(.timestamp != null)) | sort_by(.timestamp) | first // {} | .timestamp // $meta.timestamp // "") as $created |
        (map(select(.timestamp != null)) | sort_by(.timestamp) | last // {} | .timestamp // $meta.timestamp // "") as $modified |
        {
            session_id: ($meta.id // "unknown"),
            first_prompt: ($first_prompt | .[0:500]),
            message_count: $total,
            user_message_count: $user_count,
            assistant_message_count: $assistant_count,
            git_branch: ($meta.git.branch // $meta.git_branch // ""),
            cwd: ($meta.cwd // ""),
            created_at: $created,
            modified_at: $modified
        }
    ' "$jsonl_path" 2>/dev/null
}

# Extract metadata from a JSONL session file.
# Returns JSON: {session_id, first_prompt, message_count, user_count, assistant_count, git_branch, cwd, created_at, modified_at}
episodic_extract_metadata() {
    local jsonl_path="$1"

    case "$(episodic_detect_source "$jsonl_path")" in
        codex) episodic_extract_metadata_codex "$jsonl_path" ;;
        *) episodic_extract_metadata_claude "$jsonl_path" ;;
    esac
}
