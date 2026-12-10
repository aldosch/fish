function mini-sync --description 'Keep the local Mini build current: merge upstream tags into aldo/patches, rebuild, reinstall'
    # Mini (vercel-labs/mini, the screenshot browser) runs from a local build
    # of ~/repos/mini (branch aldo/patches). This function:
    #
    #   1. fast-forwards the patch branch to origin
    #   2. merges the newest upstream tag into the branch
    #   3. installs deps (pnpm --frozen-lockfile against npmjs.org, bypassing
    #      the internal npm mirror in ~/.npmrc which 401s for plain installs)
    #      and rebuilds with electron-builder
    #      (ad-hoc signing: the configured identity is upstream's)
    #   4. reinstalls to /Applications and re-signs with the stable
    #      "aldo-local" identity so TCC grants (Screen Recording — Mini's
    #      whole job) persist across rebuilds
    #
    # Requires bun (build runner/bundler) + pnpm (dep install).
    #
    # Called by:
    #   - scripts/maintenance/maintenance.sh (daily, 10:00)
    #   - `nixx` full update (mini step in the DAG)
    #   - `mini-sync` (manual)

    set -l repo ~/repos/mini
    set -l branch aldo/patches
    set -l app /Applications/Mini.app
    set -l stamp_dir ~/.local/state/mini
    set -l stamp $stamp_dir/build-head

    # --- repo present and clean? ---
    if not test -d $repo/.git
        echo "mini-sync: ~/repos/mini not found (clone vercel-labs/mini there first)"
        return 1
    end

    if not command -sq bun
        echo "mini-sync: bun not found (brew install bun)"
        return 1
    end

    if not git -C $repo diff --quiet 2>/dev/null; or not git -C $repo diff --cached --quiet 2>/dev/null
        echo "mini-sync: ~/repos/mini has uncommitted changes, skipping"
        return 1
    end

    git -C $repo checkout $branch --quiet 2>/dev/null

    # --- newest upstream tag already merged? ---
    git -C $repo fetch origin --tags --quiet 2>/dev/null
    set -l latest (git -C $repo tag -l 'v[0-9]*' --sort=-v:refname | head -1)

    if test -z "$latest"
        echo "mini-sync: no upstream tags found"
        return 1
    end

    set -l reason ""

    if not git -C $repo merge-base --is-ancestor $latest $branch 2>/dev/null
        echo "mini-sync: merging $latest into $branch"
        if not git -C $repo merge --no-edit $latest --quiet
            git -C $repo merge --abort 2>/dev/null
            echo "mini-sync: merge conflict for $latest — resolve manually in ~/repos/mini, then run mini-sync again"
            return 1
        end
        set reason "merged $latest"
    end

    # --- rebuild when the installed app is behind HEAD (also covers a deleted
    # app or fresh clones) ---
    set -l head (git -C $repo rev-parse HEAD)
    set -l built (cat $stamp 2>/dev/null)

    if test "$built" = "$head" -a -d "$app"
        echo "mini-sync: mini is current ("(git -C $repo describe --tags --always)")"
        return 0
    end

    if test -z "$reason"
        set reason "rebuild (app is behind "(git -C $repo describe --tags --always)")"
    end

    # --- 1. deps: pnpm against npmjs.org (see header note) ---
    echo "mini-sync: installing deps ("$reason")"
    if not npm_config_registry=https://registry.npmjs.org pnpm install --frozen-lockfile --dir $repo >/dev/null 2>$repo/.pnpm-install.log
        echo "mini-sync: pnpm install failed — see ~/repos/mini/.pnpm-install.log (installed app untouched)"
        return 1
    end

    # --- 2. build: bundle the shell, then package Mini.app (ad-hoc signed) ---
    echo "mini-sync: building Mini.app"
    if not env -C $repo CSC_IDENTITY_AUTO_DISCOVERY=false bun run build:dir >/dev/null 2>$repo/.electron-builder.log
        echo "mini-sync: build failed — see ~/repos/mini/.electron-builder.log (installed app untouched)"
        return 1
    end

    # --- 3. install ---
    if not test -d "$repo/release/mac-arm64/Mini.app"
        echo "mini-sync: build succeeded but app bundle missing at release/mac-arm64/Mini.app"
        return 1
    end

    if test -d $app
        # Quit the running app so the bundle can be replaced cleanly
        osascript -e 'tell application "Mini" to quit' >/dev/null 2>&1
        sleep 1
        rm -rf $app
    end

    if not cp -R "$repo/release/mac-arm64/Mini.app" $app
        echo "mini-sync: install to /Applications failed"
        return 1
    end

    # --- 4. re-sign with the stable "aldo-local" identity ---
    # electron-builder skips signing (upstream's identity isn't in this
    # keychain) but still renames the Electron helper bundles, leaving nested
    # code with stale seals. Deep re-sign everything with the self-signed
    # "aldo-local" identity (login keychain): a stable designated requirement
    # means TCC grants (Screen Recording etc.) persist across rebuilds
    # instead of re-prompting. Entitlements: entitlements.mac.plist
    # (non-restricted — the passkey plist needs upstream's Developer ID
    # profile and refuses to launch).
    if not codesign --force --deep --sign aldo-local --options runtime \
        --entitlements $repo/build/entitlements.mac.plist $app
        echo "mini-sync: re-signing failed — TCC grants will reset on next launch"
        return 1
    end

    mkdir -p $stamp_dir
    git -C $repo rev-parse HEAD >$stamp

    echo "mini-sync: installed "(git -C $repo describe --tags --always)" at "(date '+%H:%M')" — restart Mini to pick it up"
    return 0
end
