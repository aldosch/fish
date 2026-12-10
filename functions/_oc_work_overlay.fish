function _oc_work_overlay --description 'Set OPENCODE_CONFIG_CONTENT for work MCPs + instructions, then run the given command'
    # 2.x resolves config layers per top-level key (last document wins), so the
    # overlay must carry the full MCP server definitions, not just enabled
    # flags: a bare {"index":{"enabled":true}} replaces the whole server map
    # and every server loses its url/command (1.x deep-merged, so the old
    # flag-only blob worked there). Deriving the blob from opencode.json also
    # keeps the overlay in sync when servers change.
    #
    # Work set: index, slack, notion, linear, email, gh_grep, things,
    # clickstate, plain. Everything else from opencode.json passes through
    # unchanged (staying at its own enabled state).
    set -lx OPENCODE_CONFIG_CONTENT (jq -c '
        {
            instructions: [
                "~/.config/opencode/instructions/research.md",
                "~/.config/opencode/instructions/assistant.md",
                "~/.config/opencode/instructions/email-style.md",
                "~/.config/opencode/instructions/design.md"
            ],
            mcp: ((.mcp // {}) | to_entries | map(
                if (.key | IN("index", "slack", "notion", "linear", "email", "gh_grep", "things", "clickstate", "plain"))
                then (.value.enabled = true)
                else .
                end
            ) | from_entries)
        }' ~/.config/opencode/opencode.json)
    $argv
end
