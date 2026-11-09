# finder-sync - back up Finder sidebar state + prefs into the dotfiles repo
#
# Finder keeps sidebar state as binary .sfl archives in
# ~/Library/Application Support/com.apple.sharedfilelist/ (favourites, top
# section, volumes, network browser, projects: every .sfl file except the
# recent-items ones) and its preferences in the com.apple.finder defaults
# domain. That directory is TCC-locked (needs Full Disk Access), so archive
# copies go through Finder itself via osascript: Finder moves its own files
# with just the terminal's Finder automation grant, no FDA needed. The
# archive format is version-tagged (.sfl3 on Sonoma/Sequoia, .sfl4 on 27),
# so files are matched by name, never by extension.
#
# The snapshot is shared between hosts (no hostname suffix): sidebar state
# and Finder prefs don't depend on the machine, unlike Rectangle whose
# shortcuts are screen-dependent. dots-autocommit commits the snapshot
# files when they change, and the postActivation hook in
# nix/modules/system.nix restores the whole snapshot once per machine
# (fresh-machine detection via a marker in ~/.local/state, outside the
# repo, so a fresh clone always triggers it).
#
# Functions:
#   finder-sync                write finder/*.sfl* + finder/com.apple.finder.plist from live state
#   finder-sync --restore      write the snapshot back over live state and reload Finder
#   __finder_sfl_ref           Finder object reference to the TCC-locked sidebar store
#   __finder_prefs_plist       filtered live com.apple.finder domain as XML plist on stdout
#
# Transient keys are filtered out of the prefs snapshot so diffs stay
# meaningful: NS* window/toolbar state (recursively, because per-folder
# view settings carry window frames in nested dicts), recents, and Finder
# Settings pane state.

function finder-sync --description 'Snapshot or restore Finder sidebar state + prefs (finder/)'
    if not type -q python3
        echo "finder-sync: python3 not found" >&2
        return 1
    end

    set -l mode snapshot
    switch (count $argv)
        case 0
            :
        case 1
            if test $argv[1] = --restore
                set mode restore
            else
                echo "finder-sync: unknown flag $argv[1], only --restore" >&2
                return 1
            end
        case '*'
            echo "usage: finder-sync [--restore]" >&2
            return 1
    end

    set -l repo ~/.config/finder
    set -l live_ref (__finder_sfl_ref)
    set -l repo_ref 'folder "finder" of folder ".config" of home'
    mkdir -p $repo
    set -l ok 1
    set -l n_archives 0

    if test $mode = snapshot
        # --- list the live store through Finder, keep sidebar archives ---
        set -l raw (osascript -e "tell application \"Finder\" to get name of every file of $live_ref" 2>/dev/null)
        if test $status -ne 0
            echo "finder-sync: Finder could not list the sidebar store (check the terminal's Finder automation grant)" >&2
            return 1
        end
        set -l names (string split ", " -- $raw)
        set -l archives
        for n in $names
            if not string match -q -- '*.sfl*' $n
                continue
            end
            # recents are junk state, everything else in the store is sidebar
            if string match -q -- '*RecentDocuments*' $n; or string match -q -- '*RecentApplications*' $n
                continue
            end
            set -a archives $n
        end
        if not set -q archives[1]
            echo "finder-sync: no sidebar archives in the live store" >&2
            set ok 0
        end
        for n in $archives
            if not osascript -e "tell application \"Finder\" to duplicate file \"$n\" of $live_ref to $repo_ref with replacing" >/dev/null 2>&1
                echo "finder-sync: Finder could not copy $n" >&2
                set ok 0
            else
                set n_archives (math $n_archives + 1)
            end
        end

        # --- prefs: filtered com.apple.finder snapshot ---
        set -l tmp $repo/com.apple.finder.plist.tmp
        if not __finder_prefs_plist >$tmp
            rm -f $tmp
            echo "finder-sync: could not export com.apple.finder" >&2
            set ok 0
        else
            mv $tmp $repo/com.apple.finder.plist
        end

        if test $ok -eq 1
            echo "finder-sync: wrote $repo ($n_archives archives + prefs)"
            return 0
        end
        return 1
    end

    # --- restore: snapshot back over live state ---
    set -l files $repo/*.sfl*
    if not set -q files[1]; and not test -f $repo/com.apple.finder.plist
        echo "finder-sync: nothing to restore in $repo" >&2
        return 1
    end
    for f in $files
        set -l n (basename $f)
        if not osascript -e "tell application \"Finder\" to duplicate file \"$n\" of $repo_ref to $live_ref with replacing" >/dev/null 2>&1
            echo "finder-sync: Finder could not restore $n" >&2
            set ok 0
        else
            set n_archives (math $n_archives + 1)
        end
    end
    set -l prefs $repo/com.apple.finder.plist
    if test -f $prefs
        if not plutil -lint $prefs >/dev/null 2>&1
            echo "finder-sync: $prefs fails plutil lint, skipping prefs" >&2
            set ok 0
        else if not defaults import com.apple.finder $prefs
            echo "finder-sync: defaults import failed" >&2
            set ok 0
        end
    end
    if test $ok -eq 1
        killall sharedfilelistd 2>/dev/null; or true
        killall Finder 2>/dev/null; or true
        echo "finder-sync: restored $n_archives archives + prefs (Finder reloaded)"
        return 0
    end
    return 1
end

function __finder_sfl_ref --description 'Finder object reference to the TCC-locked sidebar store'
    echo 'folder "com.apple.sharedfilelist" of folder "Application Support" of folder "Library" of home'
end

function __finder_prefs_plist --description 'Filtered live com.apple.finder domain as XML plist on stdout'
    python3 -c '
import plistlib, subprocess, sys
NOISE_PREFIX = ("NS",)
NOISE_KEYS = {
    "DataSeparatedDisplayNameCache",   # empty cache
    "FXPreferencesWindow.Location",    # Finder Settings pane window state
    "FXRecentFolders",                 # recents
    "LastTrashState",                  # trash churn
    "PreferencesWindow.LastSelection", # Finder Settings pane state
    "RecentMoveAndCopyDestinations",   # recents
    "RecentsArrangeGroupViewBy",       # recents view state
    "SearchRecentsSavedViewStyleVersion", # recents
}
def clean(d):
    return {k: v for k, v in d.items()
            if not k.startswith(NOISE_PREFIX) and k not in NOISE_KEYS}
def deep(o):
    if isinstance(o, dict):
        return {k: deep(v) for k, v in clean(o).items()}
    if isinstance(o, list):
        return [deep(v) for v in o]
    return o
raw = subprocess.run(
    ["defaults", "export", "com.apple.finder", "-"],
    capture_output=True, check=True
).stdout
plistlib.dump(deep(plistlib.loads(raw)), sys.stdout.buffer, sort_keys=True)
'
end
