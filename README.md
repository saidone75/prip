# Paranoid Ripper

Shell utilities for ripping audio CDs, converting FLAC albums, and copying metadata.

I originally created these scripts around the early 2000s but I still use them today.

| Script       | Purpose                                                    |
|--------------|------------------------------------------------------------|
| `prip.sh`    | Rip CDs to FLAC, verifying two independent reads.          |
| `norm.sh`    | Convert FLAC albums to MP3/Vorbis with tags and cover art. |
| `rencode.sh` | Rebuild MP3/Vorbis albums using `norm.sh`.                 |
| `cpmd.sh`    | Copy FLAC tags and cover art without re-encoding.          |
| `msync.bb`   | Sync FLAC/MP3 files, preserving artist/album folders.      |
| `verify.bb`  | Verify FLAC audio checksums.                               |
| `rip-track.bb` | Repeat a single CD track extraction and recommend a WAV when the reads agree. |
| `mdiff.bb` | Compare trial audio sample by sample and inspect cdparanoia callbacks. |

## Examples

```bash
# Rip into a new directory; unreadable sectors are retried indefinitely.
bash prip.sh -m "/music/Artist/2026 - Album"

# After the normal rip above, run the next unused trial (c through z) with -Z and compare it with a and b.
bash prip.sh -m "/music/Artist/2026 - Album" -r

# Request 4x read speed (also available with -r; drive support varies).
bash prip.sh -m "/music/Artist/2026 - Album" -r -s 4

# Create MP3 and Ogg Vorbis copies (defaults: MP3 V0, Vorbis quality 6).
MP3=1 OGG=1 bash norm.sh -f "/music/Artist/2026 - Album"

# Rebuild MP3 copies in a library.
bash rencode.sh -f "/music"

# Preview metadata matches; remove -n to apply changes.
bash cpmd.sh -s "/original/flac" -d "/destination/flac" -n

# Preview an MP3 sync: Artist/Album/mp3/track.mp3 becomes Artist/Album/track.mp3.
# Remove -n to copy, or use -t flac to select FLAC files.
./msync.bb -s "/music" -d "/portable/music" -t mp3 -n

# Also preview deletion of MP3 files no longer present in the source.
./msync.bb -s "/music" -d "/portable/music" -t mp3 --delete -n

# Verify ripped audio against saved checksums.
./verify.bb -f "/music"

# Re-read CD track 9 into a new directory.
./rip-track.bb 9 -r 20 -s 4

# Summarize audio differences across trial-a through trial-z.
./mdiff.bb -f "/music/Artist/2026 - Album"

# Write the full per-sample report or show only track 09 callbacks grouped by trial.
./mdiff.bb -f "/music/Artist/2026 - Album" --full > comparison.tsv
./mdiff.bb -f "/music/Artist/2026 - Album" --callbacks track09

```

`msync.bb` requires an album list and automatically reads [msync.albums](msync.albums)
beside the script. A missing list causes an error before copying or deleting.
Add one exact album name (matching all artists) or relative `Artist/Album` path
per line. Matching is case-sensitive. A single leading `#` excludes an album;
remove it to synchronize the album. Blank lines and `##` instruction lines are
ignored, including after indentation. Albums not listed are excluded; an
exclusion wins if the same album is also enabled. Use `--albums FILE` to override it.
Only explicitly enabled albums are copied. With `--delete`, destination files of
the selected format from commented or unlisted albums are removed as well.

Generate a list with every album excluded, then remove `#` from the albums to sync:

```bash
./albums-all.sh "/music"
```

With no arguments, `albums-all.sh` scans the current directory. It writes
`msync.albums` in the current directory and backs up an existing file to
`msync.albums.bak`, replacing previous backup if any.
Existing included/excluded choices are preserved; if the current list is missing,
choices are recovered from `.bak`. New albums start excluded, missing albums are
removed, and entries remain alphabetically sorted by relative path, ignoring `#`.

By default, destination files with matching size are skipped; `--force` transfers
them anyway. `--delete` removes only files of the selected format that have no
source counterpart, including tracks from removed albums, and prunes their empty
parent directories. Other formats and non-audio files are retained. Deletions run
only after all transfers succeed. Use `-n` to preview without changing anything.

`rip-track.bb` stops when its first two successful reads match or when at least
75% of four or more successful reads have the same audio checksum. It keeps
each WAV and its log in a new directory such as `track9-retry`. Use `-r` to set
the maximum number of attempts (default: 12). Use `-s` to request a read speed.
Omit it to use the default cdparanoia speed.

`mdiff.bb` needs the trial WAV or FLAC files for sample comparisons. The
`--callbacks` mode reads only the saved cdparanoia logs.

## Requirements

Bash, standard Linux command-line tools, `cdparanoia`, `flac`/`metaflac`,
`eject`, `lame`, `oggenc`, ImageMagick, VLC (`cvlc`), and rsync 3.2.3 or later.
Babashka (`bb`) is required for `msync.bb`, `verify.bb`, `rip-track.bb`, and `mdiff.bb`.
`rip-track.bb` also uses `cdparanoia` and `ffmpeg`. Audio comparisons in
`mdiff.bb` use `ffmpeg`, `ffprobe`, and `sha256sum`.

## License

Released under the [MIT License](LICENSE).
