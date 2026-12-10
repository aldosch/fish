function tinycast-sync --description 'Keep the locally-patched Tinycast current: merge upstream tags into aldo/patches, rebuild, reinstall'
    # Tinycast runs from a local build of ~/repos/tinycast (branch aldo/patches)
    # that hides the launcher placeholder text and the footer action pill
    # ("Run System Action ⏎ / Actions ⌘K"). Return and ⌘K still work.
    # The brew cask was removed from apps.nix — zap would uninstall the local
    # app. This function:
    #
    #   1. checks out aldo/patches (clone of abue-ammar/tinycast, no fork)
    #   2. merges the newest upstream stable tag into the branch (betas skipped)
    #   3. rebuilds the app (xcodebuild, unsigned) and reinstalls to
    #      /Applications when HEAD changed
    #   4. re-signs with the stable "aldo-local" identity so TCC grants
    #      (Accessibility) persist across rebuilds
    #
    # Requires full Xcode (xcodebuild); DEVELOPER_DIR is set explicitly so the
    # global xcode-select (currently CommandLineTools) is left untouched.
    #
    # Called by:
    #   - scripts/maintenance/maintenance.sh (daily, 10:00)
    #   - `nixx` full update (tinycast step in the DAG)
    #   - `tinycast-sync` (manual)

    set -l repo ~/repos/tinycast
    set -l branch aldo/patches
    set -l app /Applications/Tinycast.app
    set -l stamp_dir ~/.local/state/tinycast
    set -l stamp $stamp_dir/build-head
    set -l xcode /Applications/Xcode.app/Contents/Developer

    # --- repo present and clean? ---
    if not test -d $repo/.git
        echo "tinycast-sync: ~/repos/tinycast not found (clone abue-ammar/tinycast there first)"
        return 1
    end

    if not test -d $xcode
        echo "tinycast-sync: Xcode not installed ($xcode required to build the macOS app)"
        return 1
    end

    if not git -C $repo diff --quiet 2>/dev/null; or not git -C $repo diff --cached --quiet 2>/dev/null
        echo "tinycast-sync: ~/repos/tinycast has uncommitted changes, skipping"
        return 1
    end

    git -C $repo checkout $branch --quiet 2>/dev/null

    # --- newest upstream stable tag already merged? (betas skipped) ---
    git -C $repo fetch origin --tags --quiet 2>/dev/null
    set -l latest (git -C $repo tag -l 'v[0-9]*' --sort=-v:refname | grep -v -- '-beta' | head -1)

    if test -z "$latest"
        echo "tinycast-sync: no upstream stable tags found"
        return 1
    end

    set -l reason ""

    if not git -C $repo merge-base --is-ancestor $latest $branch 2>/dev/null
        echo "tinycast-sync: merging $latest into $branch"
        if not git -C $repo merge --no-edit $latest --quiet
            git -C $repo merge --abort 2>/dev/null
            echo "tinycast-sync: merge conflict for $latest — resolve manually in ~/repos/tinycast, then run tinycast-sync again"
            return 1
        end
        set reason "merged $latest"
    end

    # --- rebuild when the installed app is behind HEAD (also covers a deleted
    # app or fresh clones) ---
    set -l head (git -C $repo rev-parse HEAD)
    set -l built (cat $stamp 2>/dev/null)

    if test "$built" = "$head" -a -d "$app"
        # A manual "Update" click inside the app replaces the bundle with the
        # official release, dropping the patches. Repo HEAD didn't move, so the
        # stamp alone can't see it — also check the signature: aldo-local
        # builds print "TeamIdentifier=not set"; the official release has a
        # real team ID.
        if codesign -dv $app 2>&1 | grep -q 'TeamIdentifier=not set'
            echo "tinycast-sync: tinycast is current ("(git -C $repo describe --tags --always)")"
            return 0
        end
        set reason "rebuild (installed app lost the aldo-local signature — the in-app updater clobbered the patches)"
    end

    if test -z "$reason"
        set reason "rebuild (app is behind "(git -C $repo describe --tags --always)")"
    end

    # --- build: xcodebuild, unsigned (the project demands a "Tinycast
    # Self-Signed" identity this keychain doesn't have; we re-sign with
    # aldo-local below) ---
    echo "tinycast-sync: building Tinycast.app ("$reason")"
    pushd $repo
    if not env -i HOME="$HOME" DEVELOPER_DIR=$xcode PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
        xcodebuild -project $repo/Tinycast.xcodeproj -scheme Tinycast \
        -configuration Release -derivedDataPath $repo/.build CODE_SIGNING_ALLOWED=NO \
        -quiet build >/dev/null 2>$repo/.xcodebuild.log
        popd
        echo "tinycast-sync: xcodebuild failed — see ~/repos/tinycast/.xcodebuild.log (installed app untouched)"
        return 1
    end
    popd

    # --- install ---
    if not test -d "$repo/.build/Build/Products/Release/Tinycast.app"
        echo "tinycast-sync: build succeeded but app bundle missing at .build/Build/Products/Release/Tinycast.app"
        return 1
    end

    if test -d $app
        # Quit the running app so the bundle can be replaced cleanly
        osascript -e 'tell application "Tinycast" to quit' >/dev/null 2>&1
        sleep 1
        rm -rf $app
    end

    if not cp -R "$repo/.build/Build/Products/Release/Tinycast.app" $app
        echo "tinycast-sync: install to /Applications failed"
        return 1
    end

    # --- re-sign with the stable "aldo-local" identity ---
    # The build above is unsigned; an ad-hoc signature changes cdhash every
    # rebuild and would invalidate TCC grants (Accessibility etc.).
    # Re-signing with the self-signed "aldo-local" identity (login keychain)
    # gives the app a stable designated requirement, so grants persist.
    # Entitlements come from the project file (codesign drops them otherwise).
    set -l ents $repo/Tinycast/Tinycast.entitlements
    if not codesign --force --sign aldo-local --options runtime --entitlements $ents $app
        echo "tinycast-sync: re-signing failed — TCC grants will reset on next launch"
        return 1
    end

    mkdir -p $stamp_dir
    git -C $repo rev-parse HEAD >$stamp

    # --- 5. back up the patch branch to the fork on Aldo's profile ---
    if not git -C $repo push fork aldo/patches --quiet 2>/dev/null
        echo "tinycast-sync: fork push failed (offline?) — local build unaffected"
    end

    echo "tinycast-sync: installed "(git -C $repo describe --tags --always)" at "(date '+%H:%M')" — restart Tinycast to pick it up"
    return 0
end
