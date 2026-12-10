function qta-log --description "Check convert-qta processing log"
    set -l n 20
    set -l follow 0
    for arg in $argv
        switch $arg
            case -f --follow
                set follow 1
            case '-*'
                # ignore other flags
            case '*'
                set n $arg
        end
    end

    set -l log_file "$HOME/Library/Logs/convert-qta.log"
    if not test -f "$log_file"
        echo "No log yet: $log_file"
        return 0
    end

    if test "$follow" -eq 1
        tail -f "$log_file"
    else
        tail -n "$n" "$log_file"
    end
end
