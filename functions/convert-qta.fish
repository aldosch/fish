function convert-qta --description "Auto-convert new .qta/.m4a meeting recordings in ~/vercel/customers to MP3"
    # launchd runs with a minimal PATH — set up what we need
    set -x PATH /run/current-system/sw/bin /opt/homebrew/bin /usr/bin /bin /usr/sbin /sbin

    set -l root "$HOME/vercel/customers"
    set -l state_dir "$HOME/.local/state/convert-qta"
    set -l log_file "$HOME/Library/Logs/convert-qta.log"
    mkdir -p "$state_dir" (dirname "$log_file")

    # Find all meeting recordings anywhere under ~/vercel/customers whose
    # containing folder name includes "meeting" (case-insensitive)
    set -l files (find "$root" -type f \( -name '*.qta' -o -name '*.m4a' \) 2>/dev/null)
    set -l matched
    for f in $files
        set -l folder (basename (dirname "$f"))
        if string match -qi '*meeting*' -- "$folder"
            set -a matched "$f"
        end
    end
    set files $matched
    if test (count $files) -eq 0
        return 0
    end

    for f in $files
        set -l dir (dirname "$f")
        set -l base (basename "$f")
        set -l name (string split -r -m1 . "$base")[1]

        # Marker name is the path relative to ~/vercel/customers (slashes
        # replaced) so identical filenames in different meeting folders
        # don't collide.
        set -l rel (string replace "$root/" '' "$f")
        set -l key (string replace -a / -- "__" "$rel")
        set -l done_marker "$state_dir/$key.done"
        set -l lock_dir "$state_dir/$key.lock"

        # Skip if already done
        if test -f "$done_marker"
            continue
        end

        set -l out "$dir/$name.mp3"

        # Skip if a same-named MP3 already exists (e.g. converted manually)
        if test -f "$out"
            touch "$done_marker"
            rm -f "$f"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] SKIP: $rel (mp3 already exists, qta removed)" >>"$log_file"
            continue
        end

        # Wait for the file to be fully written (up to 30s — recordings
        # grow while QuickTime is still recording; a later run picks it up)
        set -l waited 0
        set -l ready true
        while lsof "$f" >/dev/null 2>&1
            if test $waited -ge 30
                echo "[$(date '+%Y-%m-%d %H:%M:%S')] SKIP: $rel still being written after 30s" >>"$log_file"
                set ready false
                break
            end
            sleep 1
            set waited (math $waited + 1)
        end

        if test "$ready" != true
            continue
        end

        # Claim the file atomically (mkdir fails if another run holds it).
        # A stale lock older than 1h means a crashed run — reclaim it.
        if test -d "$lock_dir"
            set -l age (math (date +%s) - (stat -f %m "$lock_dir"))
            if test $age -le 3600
                continue
            end
            rmdir "$lock_dir"
        end
        if not mkdir "$lock_dir" 2>/dev/null
            continue
        end

        echo "[$(date '+%Y-%m-%d %H:%M:%S')] Processing: $rel" >>"$log_file"

        # Extract the standard stereo track, encode MP3 (Slack-friendly)
        # Unique temp name per process — a manual run can overlap the
        # launchd agent, and two concurrent conversions must not share it
        set -l tmp "$dir/.$name.converting.$fish_pid.mp3"
        ffmpeg -hide_banner -y -i "$f" \
            -map 0:a:0 \
            -c:a libmp3lame -b:a 128k \
            "$tmp" >>"$log_file" 2>&1
        if test $status -ne 0
            rm -f "$tmp"
            rmdir "$lock_dir"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: ffmpeg failed for $rel" >>"$log_file"
            continue
        end

        mv -f "$tmp" "$out"
        if test $status -eq 0
            touch "$done_marker"
            # Only once the MP3 is in place: remove the original
            rm -f "$f"
            rmdir "$lock_dir"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] Done: $out (qta removed)" >>"$log_file"
        else
            rm -f "$tmp"
            rmdir "$lock_dir"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: failed moving mp3 for $rel" >>"$log_file"
        end
    end
end
