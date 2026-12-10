# nixx - system update and build tool
#
#  - nixx        - full update: nix, pnpm globals, brew, neovim, skills, etc.
#                  Independent tasks run in parallel via a DAG scheduler.
#                  Sudo is authenticated once; a background keep-alive refreshes
#                  the timestamp every 60 s so it never expires mid-run.
#                  The skills step uses skills-sync, which fetches all repo
#                  pushed_at timestamps in parallel and only updates changed skills.
#  - nixx l      - build and apply using current lock file (no updates).
#                  Uses the same DAG scheduler: build → apply → (gc ‖ brew cleanup).
#                  If build fails, apply and cleanup are blocked, not run on stale state.
#  - nixx locked - same as nixx l
#  - nixx b      - build only (no apply, no updates). Single step, no DAG.
#  - nixx a      - apply only (assumes already built).
#                  Uses the DAG scheduler: apply → (gc ‖ brew cleanup).
#
# Flags:
#  -v / --verbose  - sequential execution with full command output (no parallelism).
#                    Dependency-aware: if a step fails, its dependents are skipped
#                    and marked blocked instead of running against stale state.
#  -ss / --skip-skills - omit the agent-skills step from the full update
#                    (skills-sync still runs via the daily maintenance task
#                    and manually). No-op on modes that don't touch skills.
#  --heal          - opt in to self-heal: on failure, opencode (plan agent)
#                    diagnoses + fixes + commits. Default is off: failures
#                    are auto-logged to TODO.md and nixx exits without
#                    stalling. Also inherited by publish-dots' secret-scan
#                    diagnosis when publish-dots runs inside a healed run.


function nixx
    # --- gum guard ---
    if not type -q gum
        echo "Error: gum is not installed. add 'gum' to nix/modules/apps.nix then run nixx l"
        return 1
    end

    # --- persistent step logs ---
    # Step logs live here (not /tmp) so failures stay investigable after a
    # reboot; 7-day retention, pruned on every run.
    set -g __nixx_log_dir "$HOME/Library/Logs/nixx"
    mkdir -p $__nixx_log_dir
    find $__nixx_log_dir -type f -mtime +7 -delete 2>/dev/null

    _aldo_dracula_apply_palette

    # --- parse flags ---
    set -g __nixx_verbose 0
    set -l mode ""
    set -l extra_args
    set -l skip_skills 0
    set -l skills_skipped 0

    for arg in $argv
        switch $arg
            case -v --verbose
                set -g __nixx_verbose 1
            case --heal
                set -g __nixx_heal_enabled 1
            case -ss --skip-skills
                set skip_skills 1
            case '*'
                if test -z "$mode"
                    set mode $arg
                else
                    set -a extra_args $arg
                end
        end
    end

    # --- helper: run a step with timeout and log capture ---
    # Used by b/a/l modes and verbose full-update. The non-verbose full-update
    # path uses __nixx_run_dag (parallel) instead.
    # Usage: __nixx_step <label> [--timeout <seconds>] <command string...>
    # Default timeout: 300s. Output is captured; log shown on failure, deleted on success.
    function __nixx_step
        set -l label $argv[1]
        set -l timeout_secs 300
        set -l cmd_parts

        # parse optional --timeout N after label
        set -l i 2
        while test $i -le (count $argv)
            if test "$argv[$i]" = --timeout
                set i (math $i + 1)
                set timeout_secs $argv[$i]
            else
                set -a cmd_parts $argv[$i]
            end
            set i (math $i + 1)
        end
        set -l cmd (string join " " $cmd_parts)

        set -l logfile $__nixx_log_dir/(string replace -ra '[^a-zA-Z0-9]' '-' $label)-(date +%s).log
        set -l t_start (date +%s)
        set -l status_code 0

        if test "$__nixx_verbose" -eq 1
            echo
            gum style --foreground $p_muted --bold "  $label"
            echo
            eval $cmd
            set status_code $status
        else
            # Run command in background, capturing output to logfile.
            # Single-shell pattern: `begin; $cmd; end` ensures the redirection
            # captures ALL output (including compound commands with ; and ||),
            # and single quotes in $cmd are parsed correctly by fish -c.
            # A watchdog kills the whole process tree if timeout is exceeded and
            # always writes the exitfile so the spinner loop below can never hang.
            set -l exitfile {$logfile}.exit
            set -l timedoutfile {$logfile}.timedout
            fish -c "begin; $cmd; end >$logfile 2>&1; echo \$status >$exitfile" &
            set -l job_pid $last_pid

            # Watchdog: after timeout_secs, kill the job's entire descendant tree
            # (job control is often off under `fish -c`, so a process-group kill is
            # unreliable — we walk the tree via pgrep instead). Crucially it also
            # marks the timeout and writes the exitfile so the spinner unblocks.
            fish -c "
                sleep $timeout_secs
                if test -f $exitfile
                    exit 0
                end
                touch $timedoutfile
                __nixx_kill_tree $job_pid TERM
                sleep 2
                __nixx_kill_tree $job_pid KILL
                # ensure spinner unblocks even if the killed child never wrote it
                test -f $exitfile; or echo 124 >$exitfile
            " &
            set -l watchdog_pid $last_pid

            gum spin --spinner dot \
                --spinner.foreground $p_purple \
                --title.foreground $p_muted \
                --title "  $label" \
                -- fish -c "while not test -f $exitfile; sleep 0.2; end"

            # kill watchdog if still running (job finished on its own)
            __nixx_kill_tree $watchdog_pid KILL 2>/dev/null
            kill $watchdog_pid 2>/dev/null

            wait $job_pid 2>/dev/null
            if test -f $timedoutfile
                set status_code 124
                echo "[nixx] killed after {$timeout_secs}s timeout" >> $logfile
            else if test -f $exitfile
                set status_code (string trim (cat $exitfile))
            else
                set status_code 1
            end
            rm -f $exitfile $timedoutfile
        end

        set -l t_end (date +%s)
        set -l elapsed (math "$t_end - $t_start")
        set -l elapsed_str (__nixx_fmt_time $elapsed)

        # result status: ok | fail | timeout (timed out at the watchdog)
        set -l result_status fail
        if test $status_code -eq 0
            set result_status ok
        else if test $status_code -eq 124
            set result_status timeout
        end

        if test $status_code -eq 0
            if test "$__nixx_verbose" -eq 1
                echo
                gum join --horizontal \
                    (gum style --foreground $p_green --bold "  ✓ Done") \
                    (gum style --foreground $p_muted " ($elapsed_str)")
            else
                gum join --horizontal \
                    (gum style --foreground $p_green "  ✓") \
                    (gum style --foreground $p_fg " $label") \
                    (gum style --foreground $p_muted " ($elapsed_str)")
            end
            set -g __nixx_results $__nixx_results "$label|$result_status|$elapsed_str|"
            rm -f $logfile
        else
            set -l reason
            if test $status_code -eq 124
                set reason " (timed out after {$timeout_secs}s)"
            end
            if test "$__nixx_verbose" -eq 1
                echo
                gum join --horizontal \
                    (gum style --foreground $p_red --bold "  ✗ Failed") \
                    (gum style --foreground $p_muted " ($elapsed_str$reason)")
            else
                gum join --horizontal \
                    (gum style --foreground $p_red "  ✗") \
                    (gum style --foreground $p_fg " $label") \
                    (gum style --foreground $p_muted " ($elapsed_str$reason)")
                gum style --foreground $p_muted "     log: $logfile"
            end
            set -g __nixx_results $__nixx_results "$label|$result_status|$elapsed_str|$logfile"
        end
    end

    # --- init tracking ---
    set -g __nixx_results
    set -g __nixx_brew_upgraded_count 0
    set -g __nixx_sudo_keep_pid 0
    set -l total_start (date +%s)

    # --- drift-check-only shortcut ---
    switch "$mode"
        case check d
            nixx-drift
            return $status
    end

    # --- resolve mode label ---
    set -l mode_label
    switch "$mode"
        case b
            set mode_label "build"
        case a
            set mode_label "apply"
        case l locked
            set mode_label "locked"
        case '*'
            set mode_label "full update"
    end

    # --- header ---
    echo
    gum style --bold --foreground $p_purple --border rounded --border-foreground $p_purple \
        --padding "0 2" --align center \
        "nixx · $mode_label" \
        (gum style --foreground $p_muted "$hostname")

    # --- sudo pre-auth + keep-alive for modes that need it ---
    switch "$mode"
        case a l locked '' '*'
            sudo -v 2>/dev/null
            if test $status -ne 0
                gum style --foreground $p_red "  ✗ sudo authentication failed"
                set -e __nixx_verbose
                set -e __nixx_results
                set -e __nixx_brew_upgraded_count
                set -e __nixx_sudo_keep_pid
                functions -e __nixx_step
                return 1
            end
            # Keep sudo timestamp alive for the entire run (macOS default
            # timestamp_timeout is 5 min; refresh every 60 s).
            fish -c "while true; sudo -v 2>/dev/null; or exit; sleep 60; end" &
            set __nixx_sudo_keep_pid $last_pid
    end

    # --- pre-apply: Rectangle settings gate ---
    # darwin-rebuild rewrites any defaults keys declared in nix on every
    # apply. Before it runs, compare live Rectangle settings against the
    # snapshot in rectangle/Rectangle.$hostname.plist and offer to back up
    # or discard the drift interactively. Abort exits here, before anything
    # touches the system. Modes without an apply step (b) skip the gate.
    switch "$mode"
        case '' a l locked
            if type -q rectangle-drift
                rectangle-drift --pre-apply
                if test $status -ne 0
                    gum style --foreground $p_orange \
                        "  ▸ aborted before apply (Rectangle settings drift)"
                    if test $__nixx_sudo_keep_pid -gt 0
                        kill $__nixx_sudo_keep_pid 2>/dev/null
                    end
                    set -e __nixx_verbose
                    set -e __nixx_results
                    set -e __nixx_brew_upgraded_count
                    set -e __nixx_sudo_keep_pid
                    functions -e __nixx_step
                    return 1
                end
            end
    end

    # --- pre-expand hostname and extra_args for command strings ---
    set -l hn $hostname
    set -l ea (string join " " $extra_args)

    # --- execute based on mode ---
    # Modes a, l, and full build a task list in DAG format and share the
    # dispatch below (verbose-sequential with dependency-aware skipping, or
    # parallel via __nixx_run_dag). Mode b is a single step with no DAG.
    #
    # Task format: section|task_id|label|timeout|dep_ids|hint|command
    set -l tasks

    switch "$mode"
        case b
            echo
            gum style --foreground $p_cyan --bold "⚙  nix build"
            __nixx_step "Building nix configuration" \
                "cd ~/.config/nix && nix build '.#darwinConfigurations.$hn.system' --extra-experimental-features 'nix-command flakes' $ea"

        case a
            set -a tasks "nix|nix-apply|Applying nix configuration|300|||cd ~/.config/nix && sudo -E ./result/sw/bin/darwin-rebuild switch --flake '.#$hn'"
            set -a tasks "cleanup|nix-gc|Collecting nix garbage|300|nix-apply||nix-collect-garbage -d"
            set -a tasks "cleanup|brew-cleanup|Cleaning up homebrew|300|nix-apply||brew cleanup"

        case l locked
            set -a tasks "nix|nix-build|Building nix configuration|300|||cd ~/.config/nix && nix build '.#darwinConfigurations.$hn.system' --extra-experimental-features 'nix-command flakes' $ea"
            set -a tasks "nix|nix-apply|Applying nix configuration|300|nix-build||cd ~/.config/nix && sudo -E ./result/sw/bin/darwin-rebuild switch --flake '.#$hn'"
            set -a tasks "cleanup|nix-gc|Collecting nix garbage|300|nix-apply||nix-collect-garbage -d"
            set -a tasks "cleanup|brew-cleanup|Cleaning up homebrew|300|nix-apply||brew cleanup"

        case '*'
            # Full update: flake, build, apply, brew, nvim, skills, etc.
            set -a tasks "nix|nix-flake|Updating nix flake|300|||__nixx_flake_update"
            set -a tasks "nix|nix-build|Building nix configuration|300|nix-flake||cd ~/.config/nix && nix build '.#darwinConfigurations.$hn.system' --extra-experimental-features 'nix-command flakes' $ea"
            set -a tasks "nix|nix-apply|Applying nix configuration|300|nix-build||cd ~/.config/nix && sudo -E ./result/sw/bin/darwin-rebuild switch --flake '.#$hn'"
            set -a tasks "nix|nix-gc|Collecting nix garbage|300|nix-apply||nix-collect-garbage -d"
            set -a tasks "brew|brew-update|Updating homebrew|60|nix-apply||brew update"
            set -a tasks "brew|brew-upgrade|Upgrading homebrew packages|600|brew-update|==> Upgrading |opencode-upgrade-check; and brew upgrade"
            set -a tasks "brew|brew-cleanup|Cleaning up homebrew|300|brew-upgrade||brew cleanup"
            set -a tasks "nvim|nvim|Updating neovim plugins|600|||nvim --headless '+Lazy! sync' '+qa!'"
            if test $skip_skills -eq 0
                set -a tasks "skills|skills|Updating agent skills|600|||skills-sync"
            else
                set skills_skipped 1
            end
            set -a tasks "chromium|chromium-ext-update|Updating Chromium extensions|120|||chromium-ext-update"
            # agent-browser: idempotent — no-op once Chrome for Testing (or an
            # auto-detected existing Chrome) is in place, so this only pays the
            # download cost on first install / fresh machines.
            set -a tasks "agent-browser|agent-browser-install|Ensuring agent-browser Chrome|600|nix-apply||agent-browser install"
            set -a tasks "claude|claude|Installing/updating claude|60|||curl -fsSL https://claude.ai/install.sh | sh"
            set -a tasks "node|node-fnm|Installing latest node (fnm)|300|||fnm install --lts && fnm default lts-latest"
            # pnpm is the brew formula now (Node 26 dropped corepack); brew
            # upgrade covers it, so no corepack enable/prepare steps here.
            set -a tasks "node|node-pnpm-globals|Updating pnpm globals|300|node-fnm||pnpm update -g </dev/null"
            set -a tasks "uv|uv-tools|Updating uv tools|120|||uv tool upgrade --all"
            set -a tasks "kew|kew-sync|Updating patched kew|600|||kew-sync"
            set -a tasks "ghostty|ghostty-sync|Updating patched ghostty|1800|||ghostty-sync"
            set -a tasks "mini|mini-sync|Updating local mini build|900|||mini-sync"
            set -a tasks "tinycast|tinycast-sync|Updating patched tinycast|900|||tinycast-sync"
            set -a tasks "opencode|opencode-plugin|Updating opencode plugin|300|node-fnm||pnpm update --dir ~/.config/opencode; or begin; rm -rf ~/.config/opencode/node_modules; and pnpm update --dir ~/.config/opencode; end"
    end

    # --- shared dispatch: modes with a task list (a, l, full) ---
    if test (count $tasks) -gt 0
        if test "$__nixx_verbose" -eq 1
            # --- verbose: sequential with full output, dependency-aware ---
            # Tasks are listed in topological order (deps before dependents).
            # If a dependency failed, skip dependents and mark them blocked
            # instead of running them against stale state.
            set -l v_ids
            set -l v_statuses
            set -l cur_section ""
            for task in $tasks
                set -l parts (string split "|" $task -m 6)
                set -l section $parts[1]
                set -l task_id $parts[2]
                set -l label $parts[3]
                set -l timeout $parts[4]
                set -l dep_ids $parts[5]
                set -l cmd $parts[7]

                # check dependencies against completed tasks
                set -l dep_failed 0
                if test -n "$dep_ids"
                    for dep_id in (string split " " -- $dep_ids)
                        for j in (seq (count $v_ids))
                            if test "$v_ids[$j]" = "$dep_id"
                                if test "$v_statuses[$j]" != ok
                                    set dep_failed 1
                                end
                                break
                            end
                        end
                    end
                end

                if test $dep_failed -eq 1
                    set -g __nixx_results $__nixx_results "$label|blocked|0s|"
                    set -a v_ids $task_id
                    set -a v_statuses blocked
                    continue
                end

                if test "$section" != "$cur_section"
                    echo
                    gum style --foreground $p_cyan --bold "⚙  $section"
                    set cur_section $section
                end
                __nixx_step "$label" --timeout $timeout "$cmd"

                # record this task's status for dependent checks
                set -l last $__nixx_results[-1]
                set -l rp (string split "|" $last)
                set -a v_ids $task_id
                set -a v_statuses $rp[2]
            end
        else
            # --- parallel: DAG scheduler ---
            echo
            __nixx_run_dag $tasks
            echo

            # Clean up success logfiles (keep failure logs for the summary)
            for r in $__nixx_results
                set -l parts (string split "|" $r)
                if test "$parts[2]" = ok -a -n "$parts[4]" -a -f "$parts[4]"
                    rm -f "$parts[4]"
                end
            end
        end
    end

    # --- summary ---
    # (printed before drift check so the full-update summary is visible, then
    #  drift check runs interactively below it)
    set -l total_end (date +%s)
    set -l total_elapsed (math "$total_end - $total_start")
    set -l total_elapsed_str (__nixx_fmt_time $total_elapsed)

    set -l fail_count 0
    set -l pass_count 0
    set -l blocked_count 0
    set -l failed_logs
    for r in $__nixx_results
        set -l parts (string split "|" $r)
        if test "$parts[2]" = ok
            set pass_count (math $pass_count + 1)
        else if test "$parts[2]" = blocked
            set blocked_count (math $blocked_count + 1)
        else
            set fail_count (math $fail_count + 1)
            if test -n "$parts[4]" -a -f "$parts[4]"
                set -a failed_logs "$parts[1]: $parts[4]"
            end
        end
    end

    set -l total_count (math $pass_count + $fail_count + $blocked_count)

    # build summary detail line
    set -l detail_parts
    if test "$__nixx_brew_upgraded_count" -gt 0
        set -a detail_parts "$__nixx_brew_upgraded_count packages upgraded"
    end
    if test $skills_skipped -eq 1
        set -a detail_parts "skills skipped"
    end
    if test $fail_count -gt 0
        set -a detail_parts "$fail_count step(s) failed"
    end
    if test $blocked_count -gt 0
        set -a detail_parts "$blocked_count step(s) blocked"
    end
    set -l detail_str (string join " · " $detail_parts)

    echo
    if test $fail_count -eq 0
        if test -n "$detail_str"
            gum style --foreground $p_green --bold --border rounded --border-foreground $p_green \
                --padding "0 2" \
                "✓  Done · $total_elapsed_str" \
                (gum style --foreground $p_muted "$detail_str")
        else
            gum style --foreground $p_green --bold --border rounded --border-foreground $p_green \
                --padding "0 2" \
                "✓  Done · $total_elapsed_str"
        end
    else
        if test -n "$detail_str"
            gum style --foreground $p_red --bold --border rounded --border-foreground $p_red \
                --padding "0 2" \
                "▲  $fail_count of $total_count steps failed · $total_elapsed_str" \
                (gum style --foreground $p_muted "$detail_str")
        else
            gum style --foreground $p_red --bold --border rounded --border-foreground $p_red \
                --padding "0 2" \
                "▲  $fail_count of $total_count steps failed · $total_elapsed_str"
        end
    end
    # list logs for failed steps
    if test (count $failed_logs) -gt 0
        for entry in $failed_logs
            gum style --foreground $p_muted "  log: $entry"
        end
    end
    echo

    # --- auto-document failures in TODO.md ---
    # /tmp logs vanish; the backlog must not. Each failed or timed-out step
    # is appended to TODO.md as an open checklist line. Deduped by step
    # label: an already-documented still-open failure isn't logged twice
    # (delete the line once fixed to re-arm the auto-log).
    if test $fail_count -gt 0; and test -f ~/.config/TODO.md
        set -l todo_docs 0
        for r in $__nixx_results
            set -l parts (string split "|" $r)
            if test "$parts[2]" = ok; or test "$parts[2]" = blocked
                continue
            end
            set -l kind failed
            if test "$parts[2]" = timeout
                set kind "timed out at its watchdog"
            end
            if not grep -qF -- "- [ ] nixx: $parts[1]" ~/.config/TODO.md
                set -l log_note ""
                if test -n "$parts[4]"
                    set log_note " — log: $parts[4]"
                end
                printf "%s\n" "- [ ] nixx: $parts[1] step $kind on $(date +%Y-%m-%d) (auto-logged) — investigate, then delete this line$log_note" >>~/.config/TODO.md
                set todo_docs (math $todo_docs + 1)
            end
        end
        if test $todo_docs -gt 0
            gum style --foreground $p_orange "  ▸ documented $todo_docs failure(s) in TODO.md"
        end
    end

    # --- auto-commit generated state churn ---
    # Lockfiles changed by this run (flake.lock, skill lockfile, lazy-lock,
    # opencode lock, TODO auto-logged lines) are committed + pushed here so
    # they never need manual staging. Runs before publish-dots so the public
    # mirrors sync the committed state.
    if type -q dots-autocommit
        dots-autocommit
    end

    # --- cleanup ---
    # kill sudo keep-alive
    if test $__nixx_sudo_keep_pid -gt 0
        kill $__nixx_sudo_keep_pid 2>/dev/null
    end
    set -e __nixx_verbose
    set -e __nixx_results
    set -e __nixx_brew_upgraded_count
    set -e __nixx_sudo_keep_pid
    # __nixx_heal_enabled is NOT unset here: the self-heal decision points
    # (publish-dots secret scan, scripts-restore, failed steps) all run
    # after this block. It's unset at the very end of the function.
    functions -e __nixx_step

    # --- publish public dotfiles (any apply-bearing mode) ---
    # Auto-approves (-y): no per-repo confirmation, no commit-message prompt.
    # Runs after full update, locked build+apply, and apply-only. Skipped for
    # build-only (nixx b): nothing was applied, so there's nothing to sync.
    # The secret scan inside publish-dots remains a hard gate; if it trips,
    # the heal diagnosis only fires on opt-in runs (--heal) so a leak is
    # never silently pushed either way.
    switch "$mode"
        case '' a l locked
            if type -q publish-dots
                publish-dots -y
            end
    end

    # --- drift check, LaunchAgent restore, self-heal ---
    switch "$mode"
        case '' '*'
            nixx-drift

            # --- restore custom LaunchAgents ---
            # Ensures any *.plist in ~/.config/scripts/*/ is loaded.
            # Stderr is captured to a temp file so _nixx_heal can diagnose
            # fish runtime errors (e.g. test syntax errors) without catching
            # gum's terminal control output on stdout.
            if type -q scripts-restore
                set -l sr_stderr $__nixx_log_dir/scripts-restore-(date +%s).err
                scripts-restore 2>$sr_stderr
                if test -s $sr_stderr
                    and grep -q '\.fish.*(line [0-9]\+):' $sr_stderr 2>/dev/null
                    if set -q __nixx_heal_enabled
                        _nixx_heal "scripts-restore error" \
                            (cat $sr_stderr | string collect) \
                            ~/.config/fish/functions/scripts-restore.fish
                    else
                        gum style --foreground $p_muted "  ⚡ self-heal disabled — rerun with --heal to diagnose"
                    end
                end
                rm -f $sr_stderr
            end

            # --- self-heal failed steps ---
            # Opt in with --heal: after all sub-commands finish, offer to
            # heal any steps that failed during the update. Uses the
            # captured logfiles. Without --heal, failures were already
            # auto-logged to TODO.md above — print a hint and move on.
            if test $fail_count -gt 0; and type -q _nixx_heal
                if not set -q __nixx_heal_enabled
                    gum style --foreground $p_muted "  ⚡ self-heal disabled — rerun with --heal to diagnose $fail_count failed step(s)"
                else
                    for entry in $failed_logs
                        set -l parts (string split ": " $entry)
                        set -l label $parts[1]
                        set -l logfile $parts[2]
                        if test -f "$logfile"
                            _nixx_heal "$label failure" \
                                (cat $logfile | string collect) \
                                ~/.config/fish/functions/nixx.fish
                        end
                    end
                end
            end
    end

    if test $fail_count -gt 0
        set -e __nixx_heal_enabled
        return 1
    end
    set -e __nixx_heal_enabled
end
