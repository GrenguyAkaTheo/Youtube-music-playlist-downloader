#!/usr/bin/env bash

# Import/set the configs -----------------------------------------------------------------------------------------

SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
source $SCRIPT_DIR/YT_sync.conf
export LC_ALL=C.UTF-8
export LANG=C.UTF-8

# Welcome messages -----------------------------------------------------------------------------------------------

if [ $WELCOME_MESSAGE -ne 0 ]; then
    echo "Hey, thanks for using this yt-playlist downloader.
Please make sure you've set up the YT_sync.conf file!!

Do NOT distrobute any files you get from using this script, and if you do, I
(@GrenguyAkaTheo on GitHub)am not responsible for any actions you've made as
of this script as it is purely a working proof of concept.

To disable this message, set 'WELCOME_MESSAGE' to 0 in YT_sync.conf"

    sleep 5
fi

# Dependency check -----------------------------------------------------------------------------------------------
# support for nix tools & package dependency checking - @ripples1253/Ripley White <3

REQUIRED_TOOLS=("yt-dlp" "ffmpeg" "mid3v2") # if these commands don't exist, error and die

if [[ -z "${IN_NIX_SHELL-}" ]] && type -p nix-shell > /dev/null 2>&1; then
    echo "found nix-shell, relaunching!"
    exec nix-shell -p $DEPS --run "$(printf "%q " "$0" "$@")"
    exit 0
fi

for tool in "${REQUIRED_TOOLS[@]}"; do
    if ! type -p "$tool" > /dev/null 2>&1; then
        echo "$tool wasn't found in your path. Please install it and run again. Or don't. I'm not your father."
        exit 1
    fi
done
echo "dependency check successful!"

# Checking if a dedicated chache dir is set to be used, and then use it ------------------------------------------

# Try to make a file in the cache dir before running the script to make sure the cache dir exists
echo "temporary file for YT_sync.sh. You can delete this file if it hasn't already been deleted automatically" > "$CACHE_DIR"/YT_dlp_cache_check.tmp

NO_CACHE=0

if [[ $CACHE_DIR == "" ]]; then
    CACHE_DIR="$SCRIPT_DIR/Cache"
    mkdir "$CACHE_DIR"
    # This is to remove the temporary cache dir thats made in SCRIPT_DIR at the end
    NO_CACHE=1
elif [ ! -f "$CACHE_DIR"/YT_dlp_cache_check.tmp ]; then
    echo "$CACHE_DIR can't be written to, please check that the drive you're using as cache is mounted and try again"
    exit 1
fi

# Remove the cache check file
rm "$CACHE_DIR"/YT_dlp_cache_check.tmp

cd "$CACHE_DIR"
# Check internet connection and music dir storage ---------------------------------------------------------------

cd "$MUSIC_DIR"

# Checks storage left
AVAILABLE_KB=$(df . | tail -1 | awk '{print $4}')
AVAILABLE_MB=$((AVAILABLE_KB / 1024))
echo "Storage Check: "$AVAILABLE_MB"MB remaining."

if [ "$AVAILABLE_MB" -lt 256 ]; then
    echo "WARNING: LOW DISK SPACE ($AVAILABLE_MB MB). Sync cancelled."
    exit 1
fi

# Checks for internet
CONNECTED=false

for i in {1..5}; do
    if ping -q -c 1 -W 1 8.8.8.8 >/dev/null 2>&1; then
       CONNECTED=true
       break
   fi
   echo "Music sync: Waiting for WiFi... (Attempt $i)"
   sleep 5
done

if [ $CONNECTED = false ]; then
    echo "ERROR: No WiFi available. Music sync will not procede."
    exit 1
fi

# Makes sure there's a filename to yt ID map file ---------------------------------------------------------------

touch "$SCRIPT_DIR/id_filename_map.txt"

# Copy id_filename_map.txt so that it can't be corrupted druring download ---------------------------------------

cp "$SCRIPT_DIR/id_filename_map.txt" "$CACHE_DIR/id_filename_map.tmp"
# This removes the pipe charicters, which yt-dlp needs happening
awk -F'|' '{print "youtube " $1}' "$SCRIPT_DIR/id_filename_map.txt" > "$CACHE_DIR/pipeless_id_filename_map.tmp"

# The main yt-dlp download command (can be edited if you want to change some flags) -----------------------------

yt-dlp \
    --cookies-from-browser "$BROWSER" \
    --extractor-args "youtube:player_client=default,web_embedded" \
    --remote-components ejs:github \
    -f "bestaudio/best" \
    -x \
    --audio-format mp3 \
    --audio-quality 0 \
    --embed-thumbnail \
    --ppa "EmbedThumbnail+ffmpeg_o:-c:v mjpeg -vf crop='ih:ih'" \
    --embed-metadata \
    --postprocessor-args "ffmpeg:-id3v2_version 3" \
    --parse-metadata "track_number:%(meta_track)s" \
    --parse-metadata "::(?P<uploader>)" \
    --parse-metadata "::(?P<creator>)" \
    --no-part \
    --no-warnings \
    --ignore-errors \
    --no-cache-dir \
    --download-archive "$CACHE_DIR/pipeless_id_filename_map.tmp" -o "%(title)s.%(ext)s" \
    --print-to-file "%(id)s|%(title)s.mp3" "$CACHE_DIR/new_songs.tmp" \
    --progress \
    "$PLAYLIST_URL"

# Append the new songs to the yt ID filename map file ----------------------------------------------------------

cat "$CACHE_DIR/new_songs.tmp" >> "$CACHE_DIR/id_filename_map.tmp" 2>/dev/null

# Count how many new songs were added, and tag them (if any we're added) ---------------------------------------

ADDED=0

if [ -f "$CACHE_DIR/new_songs.tmp" ]; then
    echo -e "\nTagging new songs..."
    while IFS='|' read -r id filename <&3; do

        if [ -f "$filename" ]; then
            echo -e "\n-----------------------------------------------------------------"
            echo "NEW FILE: $filename"
            read -p "DISPLAY NAME (Leave blank to use filename): " user_input
            if [ -z "$user_input" ]; then
                CLEAN_TITLE="${filename%.*}"
            else
                CLEAN_TITLE="$user_input"
            fi
            mid3v2 -t "$CLEAN_TITLE" "$filename"
            echo "Saved title tag as: $CLEAN_TITLE"
        fi

        ADDED=$(($ADDED+1))

    done 3< "$CACHE_DIR/new_songs.tmp"

else
    echo -e "\nNo new songs downloaded, skipping tagging."
fi

# See what songs need deleting, and delete them ------------------------------------------------------------------

REMOVED=0

yt-dlp --get-id --flat-playlist --no-warnings "$PLAYLIST_URL" > "$CACHE_DIR/online_ids.tmp"

# Checks if there are actually any songs to delete
if [ -f "$CACHE_DIR/id_filename_map.tmp" ]; then
    while IFS='|' read -r id filename; do
        [ -z "$id" ] && continue
        if ! grep -qFx -- "$id" "$CACHE_DIR/online_ids.tmp"; then
            echo "$filename" >> "$CACHE_DIR/files_to_delete.tmp"
        fi
    done < "$CACHE_DIR/id_filename_map.tmp"
fi

# If there are songs to delete, ask if you want to delete them
if [ -f "$CACHE_DIR/files_to_delete.tmp" ]; then

    echo "These songs were found on your drive, but not on your youtube playlist;"
    cat "$CACHE_DIR/files_to_delete.tmp"
    printf "Do you want to delete them? [y/N]: "
    read -r reply

    case "$reply" in
        [yY]|[yY][eE][sS])
            # Deletes songs
            while IFS= read -r filename; do
                [ -z "$filename" ] && continue
                target="$MUSIC_DIR/$filename"
                if [ -f "$target" ]; then
                    rm -- "$target"
                    echo "$filename deleted"
                    REMOVED=$((REMOVED + 1))
                else
                    echo "ERROR: Unable to find $target" >&2
                fi
            done < "$CACHE_DIR/files_to_delete.tmp"

            if [ "${REMOVED:-0}" -gt 0 ] && [ -f "$CACHE_DIR/id_filename_map.tmp" ]; then
                awk -F'|' '
                    NR == FNR {
                        if (length($0) > 0) drop[$0] = 1
                        next
                    }
                    !($2 in drop)
                ' "$CACHE_DIR/files_to_delete.tmp" "$CACHE_DIR/id_filename_map.tmp" > "$CACHE_DIR/id_filename_map.tmp.new" \
                    && mv -- "$CACHE_DIR/id_filename_map.tmp.new" "$CACHE_DIR/id_filename_map.tmp"
            fi
            ;;
        *)
            echo "Deletion cancelled."
            ;;
    esac
fi

# Move new songs to the music dir ------------------------------------------------------------------------------

mv "$CACHE_DIR/id_filename_map.tmp" "$SCRIPT_DIR/id_filename_map.txt"
mv -- "$CACHE_DIR"/*.mp3 "$MUSIC_DIR"/ 2>/dev/null

# Update the playlist file -------------------------------------------------------------------------------------

if [[ $ADDED -gt 0 || $REMOVED -gt 0 ]]; then
    cp "$PLAYLIST_FILE" "$CACHE_DIR/$(basename $PLAYLIST_FILE).tmp"
    echo "Songs were added or removed, updating playlist"
    ls -1 *.mp3 > "$CACHE_DIR/$(basename $PLAYLIST_FILE).tmp"
    ls -1 "$OTHER_SONGS_FOLDER"/* >> "$CACHE_DIR/$(basename $PLAYLIST_FILE).tmp"
    mv -- "$CACHE_DIR/$(basename $PLAYLIST_FILE).tmp" "$PLAYLIST_FILE" 2>/dev/null
fi

# Update the sync log ------------------------------------------------------------------------------------------

# Simple terminal overview of what happened
echo "-----------------------------------------------------------------"
echo "Added: $ADDED songs | Deleted: $REMOVED songs"
echo "Check $SCRIPT_DIR/sync_log.txt for more info"

# Make sure a log file exists
touch "$SCRIPT_DIR/sync_log.txt"

{
  echo "Sync Session: $(date)"
  echo "Added: $ADDED | Deleted: $REMOVED"
  echo ""
  echo "Songs added (YouTube ID|File name);"
  cat "$CACHE_DIR/new_songs.tmp" 2>/dev/null
  echo ""
  echo "Songs deleted (File name);"
  cat "$CACHE_DIR/files_to_delete.tmp" 2>/dev/null
  echo "-----------------------------------------------------------------"
} >> "$SCRIPT_DIR/sync_log.txt"

# Remove the temp files -----------------------------------------------------------------------------------------

cd "$SCRIPT_DIR"

if [ $NO_CACHE -eq 1 ]; then
    rm -r "$CACHE_DIR"
else
    rm "$CACHE_DIR"/*
fi

# A few messages ------------------------------------------------------------------------------------------------

# This is a revision of the first proper bash script I ever made, the original one was heavily vibe coded because I had no idea what I was doing, although this version was written mostly by hand (besides from a few lines that were taken from various parts of stackoverflow.com lol). This revision is also more efficiant in how it uses temporary files, and has the option for a cache drive!! (I added this because I found a 16GB Intel Optane drive and wanhted to set it up as a cache for stuff on my PC lmao). Anyway, hope you had fun reading through this script, I tried to make it as readable as I could :3

# Also shoutout to all the IT lab admins at CBC college, there's no way I would have ended up making script if you guys didn't exist (even though you played no roll in actually making the script (Other than Ripley, my amazing boyfriend, who made the dependacy check for this)), and your all just great friends and co-workers in general!!
