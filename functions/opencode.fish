function opencode --wraps=opencode --description 'opencode with theme-mode lock auto-cleared so the theme follows macOS light/dark'
    set -l kv ~/.local/state/opencode/kv.json

    function _opencode_clear_theme_lock
        set -l kv $argv[1]
        test -f "$kv"; or return
        jq -ce 'del(.theme_mode_lock, .theme_mode)' "$kv" > "$kv.tmp" 2>/dev/null && mv "$kv.tmp" "$kv"
    end

    # Prefer the patched local build (~/.local/bin/opencode, from
    # ~/repos/opencode branch aldo/patches-v2.2.6, kept current via oc-stage;
    # opencode-sync rebuilds the approved HEAD on demand). Brew
    # (/opt/homebrew/bin/opencode) stays as the fallback when no local build
    # exists.
    if test -x ~/.local/bin/opencode
        set -l bin ~/.local/bin/opencode
        _opencode_clear_theme_lock $kv
        # Live sessions always land in opencode.db. A build that skipped the
        # version pin compiles to a 0.0.0-<branch> channel whose branch-scoped
        # database makes the whole session list look wiped (2026-12-10).
        set -lx OPENCODE_DISABLE_CHANNEL_DB 1
        command $bin $argv
        set -l code $status
        _opencode_clear_theme_lock $kv
        functions -e _opencode_clear_theme_lock
        return $code
    end

    _opencode_clear_theme_lock $kv
    set -lx OPENCODE_DISABLE_CHANNEL_DB 1
    command /opt/homebrew/bin/opencode $argv
    set -l code $status
    _opencode_clear_theme_lock $kv
    functions -e _opencode_clear_theme_lock
    return $code
end
