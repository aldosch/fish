function ocv --wraps=opencode --description 'opencode + work MCPs (no args = TUI) or opencode run --auto with a prompt'
    set -l log $HOME/.local/share/opencode/log/ocv-debug-(date +%Y-%m-%dT%H%M%S).log
    ln -sf $log $HOME/.local/share/opencode/log/debug-latest.log
    # --standalone: v2 TUIs connect to the shared background service, which read
    # its config (all MCPs disabled) at ITS boot — per-launch env overlays never
    # reach it. A private server boots with the overlay env, so work MCPs turn on.
    switch "$argv[1]"
        case -s --session -c --continue
            _oc_work_overlay opencode --standalone --log-level debug --print-logs $argv 2>$log
        case ''
            _oc_work_overlay opencode --standalone --log-level debug --print-logs 2>$log
        case '*'
            _oc_work_overlay opencode --standalone --log-level debug --print-logs run --agent build --auto (string join " " $argv) 2>$log
    end
end
