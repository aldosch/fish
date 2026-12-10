# octools - check opencode local plugins the way `opencode mcp ls` checks MCPs
#
# Usage:
#   octools            # global plugins (~/.config/opencode/plugins) + project .opencode/plugins
#   octools --live     # also boot a headless `opencode serve` and verify the tool count
#
# A plugin file is OK when it imports cleanly in bun and the default export is a
# Plugin.define shape (id + setup or effect). The --live pass fails when the
# instance registers no tools at all.
# Exit 0 = all good, 1 = failures (so `nixx check` can consume it).

function octools --description 'check opencode local plugins: exist, load, registered'
    _aldo_dracula_apply_palette

    set -l script $HOME/.config/fish/scripts/octools-check.ts
    if not test -f $script
        gum style --foreground $p_red "  ✗ fish/scripts/octools-check.ts not found"
        return 2
    end

    if not type -q bun
        gum style --foreground $p_red "  ✗ bun not found (required to validate plugin files)"
        return 2
    end

    set -l dirs $HOME/.config/opencode/plugins
    # project plugins when run inside a repo with a local .opencode dir
    if test -d .opencode/plugins
        set dirs $dirs $PWD/.opencode/plugins
    end

    set -l live 0
    if contains -- --live $argv; or contains -- -l $argv
        set live 1
    end

    set -l tmpout (mktemp /tmp/octools-XXXXXX)
    set -l rc 0

    if test $live -eq 0
        bun $script $dirs >$tmpout 2>&1
        set rc $status
    else
        # --- live mode: throwaway headless instance + registration check ---
        # v2 serves the API under /api with basic auth (username always
        # "opencode"), so pin OPENCODE_PASSWORD for the boot. Plugins load
        # asynchronously (server answers with what is loaded now), so poll
        # until every OK id from the file scan goes active or we time out.
        set -l serve_bin $HOME/.local/bin/opencode
        test -x $serve_bin; or set serve_bin /opt/homebrew/bin/opencode
        set -l port (jot -r 1 4900 4999 2>/dev/null; or echo 4937)
        set -l pw oc-octools-(date +%s)
        sh -c "exec env OPENCODE_PASSWORD='$pw' '$serve_bin' serve --port $port --hostname 127.0.0.1" >/tmp/octools-serve-$port.log 2>&1 </dev/null &
        set -l serve_pid $last_pid

        bun $script $dirs >$tmpout 2>&1
        set rc $status

        set -l ok_ids
        for line in (cat $tmpout)
            set -l p (string split \t -- $line)
            if test "$p[1]" = OK
                set -a ok_ids $p[2]
            end
        end

        set -l tries 0
        set -l all_active 0
        while test $tries -lt 30
            set -l active_ids (curl -sf -u "opencode:$pw" "http://127.0.0.1:$port/api/plugin?directory=/" 2>/dev/null | jq -r '.data[]? | select(.source.type != "builtin" and .state.status == "active") | .id' 2>/dev/null)
            set all_active 1
            for id in $ok_ids
                if not contains -- $id $active_ids
                    set all_active 0
                    break
                end
            end
            if test $all_active -eq 1; and test (count $ok_ids) -gt 0
                break
            end
            # no plugins declared: one successful response is enough
            if test (count $ok_ids) -eq 0; and test -n "$active_ids"
                set all_active 1
                break
            end
            sleep 0.5
            set tries (math $tries + 1)
        end

        if test $all_active -ne 1
            for id in $ok_ids
                printf 'FAIL\t%s\tlive\tnot active on the live instance within 15s\n' $id >>$tmpout
            end
            set rc 1
        end

        kill $serve_pid 2>/dev/null
        wait $serve_pid 2>/dev/null
    end

    __octools_pretty <$tmpout
    rm -f $tmpout

    if test $rc -eq 0
        if test $live -eq 1
            gum join --horizontal \
                (gum style --foreground $p_green "  ✓") \
                (gum style --foreground $p_fg " all opencode plugins load and register")
        else
            gum join --horizontal \
                (gum style --foreground $p_green "  ✓") \
                (gum style --foreground $p_fg " all opencode plugins load")
        end
    else if test $rc -eq 2
        gum style --foreground $p_red "  ✗ octools: check could not run (see output above)"
    else
        gum style --foreground $p_red "  ✗ opencode plugins have failures"
    end
    return $rc
end

function __octools_pretty
    while read -l line
        set -l parts (string split \t -- $line)
        switch $parts[1]
            case OK
                gum join --horizontal \
                    (gum style --foreground $p_green "  ✓") \
                    (gum style --foreground $p_fg " $parts[2]") \
                    (gum style --foreground $p_muted "  "(string replace $HOME '~' -- $parts[3]))
            case LIVE
                if test "$parts[3]" = registered
                    gum join --horizontal \
                        (gum style --foreground $p_green "  ✓") \
                        (gum style --foreground $p_fg " $parts[2]") \
                        (gum style --foreground $p_muted "  registered in live instance")
                else
                    gum join --horizontal \
                        (gum style --foreground $p_red "  ✗") \
                        (gum style --foreground $p_fg " $parts[2]") \
                        (gum style --foreground $p_red "  NOT registered in live instance")
                end
            case FAIL
                gum join --horizontal \
                    (gum style --foreground $p_red "  ✗") \
                    (gum style --foreground $p_fg " $parts[2]") \
                    (gum style --foreground $p_red "  $parts[4]")
            case ERROR
                gum style --foreground $p_red "  ✗ $parts[2]"
        end
    end
end
