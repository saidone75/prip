#!/bin/bash

# GlaxoSmithKline R&D Verona, Italy
# Author: Marco Marini
# Description: Compare two corrected CD reads, or add an uncorrected third read to a previous rip.
# License: MIT (see LICENSE)
# SPDX-License-Identifier: MIT

set -Eeuo pipefail
shopt -s nullglob nocaseglob

DEBUG=${DEBUG:-1}
workdir=
summary=
started=$SECONDS
stage=initialization
verified=no
failure=
trials=(trial-a trial-b)

summarize_read_events() {
    awk '
        function report(    event, count, names, i, j, name) {
            if (track == "") return

            printf "%s: %d callbacks captured\n", track, total
            if (!total) {
                print "  No callback data available"
                return
            }

            count = 0
            for (event in events) {
                names[++count] = event
            }
            # Portable insertion sort: do not require GNU awk asorti().
            for (i = 2; i <= count; i++) {
                name = names[i]
                j = i - 1
                while (j >= 1 && names[j] > name) {
                    names[j + 1] = names[j]
                    j--
                }
                names[j + 1] = name
            }
            for (i = 1; i <= count; i++)
                printf "  %s: %d\n", names[i], events[names[i]]
            if (!count)
                print "  No non-routine callbacks recorded; this alone does not verify the audio"
        }

        /^outputting to / {
            report()
            track = substr($0, length("outputting to ") + 1)
            total = 0
            for (event in events) delete events[event]
        }

        /^##: / && track != "" {
            total++
            if (match($0, /\[[^]]+\]/)) {
                event = substr($0, RSTART + 1, RLENGTH - 2)
                if (event !~ /^(read|verify|wrote|finished|overlap)$/)
                    events[event]++
            }
        }

        END {
            if (track == "")
                print "No track markers found"
            else
                report()
        }
    ' "$1"
}

write_summary() {
    local status=$? logfile trial
    trap - EXIT ERR

    if [[ -n $summary ]]; then
        {
            for trial in "${trials[@]}"; do
                logfile="$workdir/logs/$trial/cdparanoia.log"
                [[ -f $logfile ]] || continue
                printf '\nRead events: %s\n' "${logfile#"$workdir"/logs/}"
                summarize_read_events "$logfile" ||
                    printf 'Could not summarize callbacks from this log.\n'
            done
            printf '\nAudio comparison and FLAC verification passed: %s\n' "$verified"
            printf 'Final stage: %s\nExit status: %s\n' "$stage" "$status"
            [[ -z $failure ]] || printf 'Error: %s\n' "$failure"
            printf 'Total elapsed seconds: %s\n' "$((SECONDS - started))"
            printf 'Finished: %(%Y-%m-%dT%H:%M:%S%z)T\n' -1
        } >> "$summary" || printf '[WARN] Could not finish summary: %s\n' "$summary" >&2

        printf '[INFO] Summary: %s\n' "$summary"
    fi

    exit "$status"
}
trap write_summary EXIT

info() { printf '[INFO] %s\n' "$*"; }
debug() { if [[ $DEBUG == 1 ]]; then printf '[DEBUG] %s\n' "$*"; fi; }
fatal() { failure=$*; printf '[FATAL] %s\n' "$*" >&2; exit 1; }

on_error() {
    local status=$?
    trap - ERR
    failure="Command failed (exit $status), line $1."
    printf '[FATAL] Command failed (exit %s), line %s.\n' "$status" "$1" >&2
    if [[ -n $workdir ]]; then
        printf 'Files and logs retained in: %s\n' "$workdir" >&2
    fi
    exit "$status"
}
trap 'on_error "$LINENO"' ERR
trap 'fatal "Interrupted; available files and logs are retained in ${workdir:-the current directory}."' INT TERM HUP

usage() {
    printf 'Usage: %s -m destination_directory [-r [-z]] [-s speed] [-x tracks] [-n retries]\n' "${0##*/}"
    printf 'Read a CD twice, encode and verify FLAC files, and compare decoded audio.\n'
    printf 'With -r, read the first unused trial (c through z) using -Z in an existing rip directory.\n'
    printf 'Add -z to -r to keep paranoia correction and retry indefinitely.\n'
    printf 'Use -n N to allow skips after N retries without progress in corrected reads (confirmation required).\n'
    printf 'Without -n, corrected reads retry indefinitely. With -r, -n requires -z.\n'
    printf 'Require both previous manifests, in logs/trial-{a,b}/ or trial-{a,b}/.\n'
    printf 'Compare a-b and the new read against both a and b; preserve the previous FLAC output and logs.\n'
    printf 'Use -s 4 to request 4x speed (any positive integer; actual support depends on the drive).\n'
    printf 'Without -s, use the default cdparanoia read speed. Applies to all reads in this invocation.\n'
    printf 'Use -x 5 or -x 6,7,8 to exclude audio tracks. Without -x, read the whole disc.\n'
    printf 'Repeat -x to combine exclusions. Use CD track numbers (1 to 99); at least one audio track must remain.\n'
    printf 'With -x the pregap is omitted and original track numbers are preserved.\n'
    printf 'With -r -x, compare a-b in full and compare the new read only on the selected tracks.\n'
    printf 'Discard track00 (the first-track pregap) after successful verification.\n'
    printf 'Without -r the destination must be new. Logs are kept under destination/logs.\n'
    printf 'Summary: logs/summary.log; with -r: logs/summary-trial-<letter>.log.\n'
}

mainproject=
extra_read=0
keep_correction=0
read_speed=
retry_limit=
skip_tracks=
while getopts ':m:s:n:x:rzh' opt; do
    case $opt in
        m) mainproject=$OPTARG ;;
        r) extra_read=1 ;;
        z) keep_correction=1 ;;
        s) read_speed=$OPTARG ;;
        x)
            [[ $OPTARG =~ ^(0?[1-9]|[1-9][0-9])(,(0?[1-9]|[1-9][0-9]))*$ ]] ||
                fatal 'Use a comma-separated list of track numbers from 1 to 99, e.g. -x 5,6.'
            skip_tracks=${skip_tracks:+$skip_tracks,}$OPTARG
            ;;
        n)
            [[ $OPTARG =~ ^[1-9][0-9]*$ ]] || fatal 'Retry limit must be a positive integer.'
            retry_limit=$OPTARG
            ;;
        h) usage; exit 0 ;;
        :) fatal "Option -$OPTARG requires an argument." ;;
        \?) usage >&2; fatal "Unknown option: -$OPTARG" ;;
    esac
done
shift "$((OPTIND - 1))"
[[ -n $mainproject && $# -eq 0 ]] || { usage >&2; exit 1; }
[[ $keep_correction == 0 || $extra_read == 1 ]] || fatal '-z requires -r.'
[[ -z $retry_limit || $extra_read == 0 || $keep_correction == 1 ]] || fatal '-n with -r requires -z.'
[[ -z $read_speed || $read_speed =~ ^[1-9][0-9]*$ ]] || fatal 'Read speed must be a positive integer, e.g. -s 4.'

for dependency in cdparanoia flac nice sha256sum diff mkdir mv rm rmdir tee awk eject; do
    command -v "$dependency" >/dev/null 2>&1 || fatal "Required command not found: $dependency"
done

if [[ -n $retry_limit ]]; then
    printf 'With -n %s, cdparanoia may skip unreadable sectors. Continue? [y/N] ' "$retry_limit" >&2
    if ! IFS= read -r answer || [[ $answer != [yY] ]]; then
        fatal 'Cancelled.'
    fi
fi

# An empty span preserves cdparanoia's normal whole-disc batch read.
spans=("")
if [[ -n $skip_tracks ]]; then
    toc=$(LC_ALL=C cdparanoia -Q 2>&1) || fatal "Could not read CD track list: $toc"
    track_list=$(awk '/Table of contents/ { audio=1 }
        audio && $1 == "TOTAL" { exit }
        audio && $1 ~ /^[0-9]+[.]$/ { print $1+0 }' <<< "$toc")
    [[ -n $track_list ]] || fatal 'No audio tracks found in CD track list.'
    IFS=, read -ra exclusions <<< "$skip_tracks"
    declare -A omitted=()
    for number in "${exclusions[@]}"; do
        number=$((10#$number))
        [[ $'\n'$track_list$'\n' == *$'\n'"$number"$'\n'* ]] ||
            fatal "Track $number is not in the CD audio track list."
        omitted[$number]=1
    done
    spans=()
    while IFS= read -r number; do
        if [[ ! ${omitted[$number]+present} ]]; then spans+=("$number"); fi
    done <<< "$track_list"
    ((${#spans[@]} > 0)) || fatal 'All audio tracks were excluded.'
fi

previous_manifest() {
    local trial=$1 path
    for path in "logs/$trial/audio.sha256" "$trial/audio.sha256"; do
        if [[ -f $path && -s $path && -r $path ]]; then
            printf '%s\n' "$path"
            return
        fi
    done
    return 1
}

manifest_a=trial-a/audio.sha256
manifest_b=trial-b/audio.sha256

# Keep -z separate because it accepts an optional retry limit.
reader_options=(cdparanoia -v -B -e)
[[ -z $read_speed ]] || reader_options+=(-S "$read_speed")
reader=("${reader_options[@]}" -z)
if [[ -n $retry_limit ]]; then
    reader=("${reader_options[@]}" "--never-skip=$retry_limit")
fi
if [[ $extra_read == 1 && $keep_correction == 0 ]]; then
    reader=("${reader_options[@]}" -Z)
fi

if [[ $extra_read == 1 ]]; then
    [[ -d $mainproject ]] || fatal "Previous rip directory not found: $mainproject"
else
    # Atomic creation prevents reusing a destination containing previous results.
    mkdir -- "$mainproject"
fi
cd -- "$mainproject"
workdir=$PWD
if [[ $extra_read == 1 ]]; then
    manifest_a=$(previous_manifest trial-a) || fatal 'Missing or empty manifest for trial-a (checked logs/trial-a and trial-a).'
    manifest_b=$(previous_manifest trial-b) || fatal 'Missing or empty manifest for trial-b (checked logs/trial-b and trial-b).'
    extra_trial=
    for letter in {c..z}; do
        candidate=trial-$letter
        for path in "$candidate" "logs/$candidate" "logs/summary-$candidate.log"; do
            if [[ -e $path || -L $path ]]; then continue 2; fi
        done
        extra_trial=$candidate
        break
    done
    [[ -n $extra_trial ]] || fatal 'No unused trial name from trial-c through trial-z.'
    trials=("$extra_trial")
    mkdir -p -- logs
    summary="$workdir/logs/summary-$extra_trial.log"
else
    mkdir -- logs
    summary="$workdir/logs/summary.log"
fi
{
    printf 'CD rip summary\nDestination: %s\n' "$workdir"
    printf 'Started: %(%Y-%m-%dT%H:%M:%S%z)T\n' -1
    printf 'Planned reads: %s\n' "${trials[*]}"
    printf 'Reader command: LC_ALL=C'
    printf ' %q' "${reader[@]}"
    printf '\n'
} > "$summary"
info "${0##*/} started. Destination: $workdir"

for trial in "${trials[@]}"; do
    mkdir -- "$trial" "$trial/flac" "logs/$trial"
    info "Reading CD: $trial"
    stage="reading $trial"
    read_started=$SECONDS
    printf '\n%s: reading started\n' "$trial" >> "$summary"
    for span in "${spans[@]}"; do
        command=("${reader[@]}")
        if [[ -n $span ]]; then command+=("$span"); fi
        {
            printf '%s reader command: LC_ALL=C' "$trial"
            printf ' %q' "${command[@]}"
            printf '\n'
        } >> "$summary"

        # Additional reads disable paranoia unless -z was requested.
        printf '[INFO] Command: LC_ALL=C'
        printf ' %q' "${command[@]}"
        printf '\n'
        (cd -- "$trial" && LC_ALL=C "${command[@]}") 2>&1 |
            tee -a "logs/$trial/cdparanoia.log" |
            awk -v trial="$trial" '
                /^outputting to / {
                    track = substr($0, length("outputting to ") + 1)
                    printf "[INFO] Reading %s: %s\n", trial, track
                    fflush()
                }
            '

    done

    printf '%s: read completed in %s seconds\n' "$trial" "$((SECONDS - read_started))" >> "$summary"
    stage="encoding and verifying $trial"
    files=("$trial"/*.wav)
    ((${#files[@]} > 0)) || fatal "No WAV tracks produced by $trial; files and logs retained in $workdir."

    : > "$trial/audio.sha256"
    for file in "${files[@]}"; do
        [[ -f $file && -s $file ]] || fatal "Invalid or empty track: $file"
        name=${file##*/}
        stem=${name%.*}
        output="$trial/flac/$stem.flac"
        log="logs/$trial/$stem.log"

        debug "Encoding $file"
        nice -n 19 flac --verify --output-name="$output" -- "$file" >"$log" 2>&1
        flac --test -- "$output" >>"$log" 2>&1

        # Hash raw decoded samples, independent of FLAC metadata and compression.
        checksum=$(flac --decode --stdout --force-raw-format --endian=little --sign=signed -- "$output" 2>>"$log" | sha256sum)
        checksum=${checksum%% *}
        printf '%s  %s\n' "$checksum" "$name" >> "$trial/audio.sha256"
    done
    printf '%s: %s tracks encoded and verified (including pregap if present)\n' "$trial" "${#files[@]}" >> "$summary"
done

# Manifests include every track name and its audio checksum, in glob order.
stage='comparing audio'
pairs=('trial-a trial-b')
if [[ $extra_read == 1 ]]; then
    pairs+=("trial-a $extra_trial" "trial-b $extra_trial")
fi
comparison_failure=
for pair in "${pairs[@]}"; do
    read -r left right <<< "$pair"
    case $left in trial-a) left_manifest=$manifest_a ;; trial-b) left_manifest=$manifest_b ;; esac
    case $right in trial-b) right_manifest=$manifest_b ;; *) right_manifest=$right/audio.sha256 ;; esac
    printf '\nDecoded audio checksums (%s vs %s)\n' "$left" "$right" >> "$summary"
    if [[ -n $skip_tracks && $right != trial-b ]]; then
        filtered_manifest="$right/$left.selected.sha256"
        awk -v selected="${spans[*]}" '
            BEGIN { n=split(selected, numbers, " "); for (i=1;i<=n;i++) keep[numbers[i]]=1 }
            $2 ~ /^track[0-9]+([.]cdda)?[.]wav$/ {
                number=$2; sub(/^track/, "", number); sub(/[.].*$/, "", number)
                if ((number+0) in keep) print
            }
        ' "$left_manifest" > "$filtered_manifest"
        left_manifest=$filtered_manifest
    fi
    if diff -u -- "$left_manifest" "$right_manifest" >> "$summary" 2>&1; then
        printf 'All checksums match.\n' >> "$summary"
    else
        comparison_status=$?
        if ((comparison_status == 1)); then
            comparison_failure='Track lists or decoded audio differ'
        else
            comparison_failure="Could not compare audio manifests (diff exit $comparison_status)"
        fi
        printf 'Comparison failed (%s vs %s): diff exit %s\n' "$left" "$right" "$comparison_status" >> "$summary"
    fi
done
[[ -z $comparison_failure ]] || fatal "$comparison_failure; all files and logs retained in $workdir."

info 'All tracks match and FLAC integrity checks passed.'
verified=yes
stage='publishing and cleaning up'

# Publish the verified output before deleting any set of source WAVs.
pregap_files=()
if [[ $extra_read == 0 ]]; then
    mv -- trial-a/flac ./flac
    pregap_files+=(flac/track00.cdda.flac flac/track00.flac)
fi
for trial in "${trials[@]}"; do
    mv -- "$trial/audio.sha256" "logs/$trial/audio.sha256"
    pregap_files+=("logs/$trial/track00.cdda.log" "logs/$trial/track00.log")
done
for pregap in "${pregap_files[@]}"; do
    if [[ -f $pregap ]]; then
        rm -- "$pregap"
        info "Discarded pregap: $pregap"
        printf 'Discarded pregap file: %s\n' "$pregap" >> "$summary"
    fi
done

for trial in "${trials[@]}"; do
    rm -- "$trial"/*.wav
    if [[ $trial != trial-a ]]; then
        rm -- "$trial/flac"/*.flac
        rmdir -- "$trial/flac"
    fi
    if [[ -n $skip_tracks && $extra_read == 1 ]]; then
        rm -- "$trial"/trial-{a,b}.selected.sha256
    fi
    rmdir -- "$trial"
done
output_files=(flac/*.flac)
printf 'Final FLAC tracks: %s\n' "${#output_files[@]}" >> "$summary"
info "${0##*/} done. FLAC files: $workdir/flac"

info 'Ejecting CD.'
stage='ejecting CD'
eject
printf 'CD ejected successfully\n' >> "$summary"
stage=completed
