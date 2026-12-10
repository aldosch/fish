# opencode-motd.fish - one-line notice for the patched opencode build state
#
# The patched opencode (~/.local/bin/opencode, ~/repos/opencode aldo/patches-*)
# only moves when Aldo runs `oc-stage approve`, so staleness is a prompt, not
# an automatic action. The daily maintenance `oc-stage sync` merges upstream
# tags, builds, and smoke-tests in a worktree, writing
# ~/.local/state/opencode/upgrade-state.json; this motd surfaces it:
#
#   - a conflict or smoke failure needs action (see TODO.md)
#   - a staged build waiting for approve (or the branch ahead of live)
#   - upstream ahead and the live build older than the nag thresholds
#     (silent < 7 days, muted 7-21, yellow past 21)
#
# Design mirrors model-catalog-motd.fish: instant (one jq call, no network),
# at most once per session and once per day, silent when current.

function __opencode_motd_show
    set -l state ~/.local/state/opencode/upgrade-state.json
    test -f "$state"; or return 1

    set -l conflict (jq -r '.conflict // false' "$state" 2>/dev/null)
    set -l smoke_failed (jq -r '.smoke_failed // false' "$state" 2>/dev/null)
    set -l staged_tag (jq -r '.staged.tag // empty' "$state" 2>/dev/null)
    set -l staged_bin ~/.local/state/opencode/staged/bin/opencode
    set -l days (jq -r '.days_behind // 0' "$state" 2>/dev/null)
    set -l merged (jq -r '.merged_tag // empty' "$state" 2>/dev/null)
    set -l latest (jq -r '.latest_tag // empty' "$state" 2>/dev/null)

    # what to nag about, highest priority first
    set -l message ""
    set -l color $p_muted
    set -l action ""

    if test "$conflict" = true; or test "$smoke_failed" = true
        set message "opencode upstream merge needs attention (TODO.md)"
        set color $p_red
        set action "oc-stage sync"
    else if test -n "$staged_tag"; and test -x $staged_bin
        set message "opencode $staged_tag staged + smoke ok"
        set color $p_orange
        set action "oc-stage test / oc-stage approve"
    else if test -n "$merged"; and test -n "$latest"; and test "$merged" != "$latest"
        if test $days -ge 21
            set message "opencode $days days behind upstream ($latest)"
            set color $p_orange
            set action "oc-stage sync"
        else if test $days -ge 7
            set message "opencode $days days behind upstream"
            set action "oc-stage sync"
        end
    end

    test -n "$message"; or return 1

    # at most once per day (and once per session)
    set -q __opencode_motd_shown; and return 1
    set -l state_dir ~/.local/state/dotfiles
    set -l state_file "$state_dir/opencode-motd"
    mkdir -p "$state_dir"
    if test -f "$state_file"; and test (cat "$state_file") = (date +%Y-%m-%d)
        return 1
    end
    date +%Y-%m-%d > "$state_file"
    set -g __opencode_motd_shown 1

    set_color $p_orange
    echo -n "◆ "
    set_color normal
    set_color $color
    echo -n "$message"
    set_color normal
    set_color $p_muted
    echo -n " → "
    set_color $p_cyan
    echo -n "$action"
    set_color normal
    echo
    return 0
end

if status --is-interactive
    __opencode_motd_show
end
