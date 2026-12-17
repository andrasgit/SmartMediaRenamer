#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Andras Kiszely
# Distributed WITHOUT ANY WARRANTY; see LICENSE for details.
set -uo pipefail

# Version 1.0.0: legacy-compatible naming; separate recursive FINAL indexes; persistent run logs and live timestamp logging; require existing root directories; named and positional arguments; configurable default paths; epoch-based filesystem timestamps, no repeated IMG/VID markers.
# Usage: ./media_rename.sh [INPUT [OUTPUT [FINAL [DUPLICATES]]]] [--dry-run]
# Requires: exiftool, GNU date, GNU stat, GNU touch, find, mv
# Only access time and modification time are changed. NTFS CreationTime is NEVER changed.

# LOGGING (one file per run, including argument and validation errors)
RUN_START=$(date '+%Y_%m_%d %H_%M_%S') || exit 2
SCRIPT_DIR=$(dirname -- "$(realpath -e -- "${BASH_SOURCE[0]}")") || exit 2
LOG_DIR="$SCRIPT_DIR/logs"
command -v tee >/dev/null || { echo 'Missing command: tee' >&2; exit 2; }
mkdir -p -- "$LOG_DIR" || exit 2
LOG_FILE="$LOG_DIR/$RUN_START.log"
# Reserve a unique name even if two runs start in the same second.
while ! (set -o noclobber; : > "$LOG_FILE") 2>/dev/null; do
  [[ -e $LOG_FILE ]] || { echo "ERROR: cannot create log: $LOG_FILE" >&2; exit 2; }
  LOG_FILE="$LOG_DIR/$RUN_START.$(date +%N).log"
done
exec > >(tee -a -- "$LOG_FILE") 2>&1
printf 'START: %s\nLOG: %s\n' "$RUN_START" "$LOG_FILE"

# Configuration is loaded after argument parsing.
CONFIG="$SCRIPT_DIR/config.json"
USE_FALLBACK=""
QUICKTIME_DEFAULT=utc
declare -A CAMERA_BY_PATH=() QUICKTIME_BY_PATH=()
CAMERA_PRIORITY=(); QUICKTIME_PRIORITY=()

usage() {
  cat <<EOF
Usage: $0 [INPUT [OUTPUT [FINAL [DUPLICATES]]]] [--dry-run]
       $0 [--input PATH] [--output PATH] [--final PATH | --final-images PATH --final-video PATH] [--duplicates PATH] [--dry-run]
       $0 --help
Defaults:
  From $CONFIG
Options: --config FILE (alias --path-list FILE) --use-fallback true|false
All configured root directories must exist and allow temporary marker-file creation.
Named options override positional values. Without --dry-run, files are moved.
EOF
}
arg_error() { echo "$*" >&2; usage >&2; exit 2; }
DRY_RUN=0
paths=()
declare -A named=()
while (( $# )); do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --use-fallback)
      (( $# >= 2 )) || arg_error "Missing value for --use-fallback (true or false)"
      case "${2,,}" in true) USE_FALLBACK=1 ;; false) USE_FALLBACK=0 ;; *) arg_error "Invalid --use-fallback value: $2 (expected true or false)" ;; esac
      shift 2 ;;
    --config|--path-list|--pathlist) (( $# >= 2 )) || arg_error "Missing config"; [[ -n $2 && $2 != -* ]] || arg_error "Invalid config path"; CONFIG=$2; shift 2 ;;
    --input|--output|--final|--final-images|--final-video|--duplicates)
      (( $# >= 2 )) || arg_error "Missing path for $1"
      [[ -n $2 && $2 != -* ]] || arg_error "Invalid path for $1"
      named[${1#--}]=$2; shift 2 ;;
    -*) arg_error "Unknown option: $1" ;;
    *) paths+=("$1"); shift ;;
  esac
done
(( ${#paths[@]} <= 4 )) || arg_error 'Too many positional paths'
command -v python3 >/dev/null || arg_error 'Missing command: python3'
# Validate JSON and emit NUL-delimited values, never executable shell code.
config_data=$(mktemp) || exit 2
if ! python3 - "$CONFIG" > "$config_data" <<'PYCONFIG'
import json, sys, re
try:
    with open(sys.argv[1], encoding='utf-8-sig') as f: c=json.load(f)
    paths=c['paths']['linux']; fallback=c['useFallback']; rules=c['pathRules']
    if type(fallback) is not bool or not isinstance(rules,list): raise ValueError('Invalid fallback or rules')
    vals=[paths['input'],paths['output'],paths['finalImages'],paths['duplicates'],paths['finalVideo']]
    if any(not isinstance(v,str) or not v.strip() for v in vals): raise ValueError('Invalid root path')
    vals.append(str(int(fallback))); seen=set()
    for r in rules:
        k,m,q=r['keyword'],r['model'],r['quicktime']
        if not isinstance(k,str) or not re.fullmatch(r'[a-zA-Z0-9_.-]+',k) or k.lower() in seen or not isinstance(m,str) or q not in ('','utc','local'): raise ValueError('Invalid or duplicate path rule')
        seen.add(k.lower()); vals.extend((k.lower(),m,q))
    if any('\x00' in v for v in vals): raise ValueError('NUL in config')
    sys.stdout.buffer.write(('\x00'.join(vals)+'\x00').encode('utf-8'))
except Exception as e:
    print('ERROR config: '+str(e),file=sys.stderr); sys.exit(2)
PYCONFIG
then rm -f -- "$config_data"; exit 2; fi
mapfile -d '' -t cfg < "$config_data"; rm -f -- "$config_data"
DEFAULT_INPUT=${cfg[0]}; DEFAULT_OUTPUT=${cfg[1]}; DEFAULT_FINAL=${cfg[2]}; DEFAULT_DUPLICATES=${cfg[3]}
DEFAULT_FINAL_VIDEO=${cfg[4]}
USE_FALLBACK=${USE_FALLBACK:-${cfg[5]}}
for ((i=6;i<${#cfg[@]};i+=3)); do
  key=${cfg[i]}; model=${cfg[i+1]}; qt=${cfg[i+2]}
  CAMERA_BY_PATH[$key]=$model
  [[ -z $model ]] || CAMERA_PRIORITY+=("$key")
  if [[ -n $qt ]]; then QUICKTIME_BY_PATH[$key]=$qt; QUICKTIME_PRIORITY+=("$key"); fi
done
INPUT=${named[input]:-${paths[0]:-$DEFAULT_INPUT}}
OUTPUT=${named[output]:-${paths[1]:-$DEFAULT_OUTPUT}}
FINAL_IMAGES=${named[final-images]:-${named[final]:-${paths[2]:-$DEFAULT_FINAL}}}
FINAL_VIDEO=${named[final-video]:-${named[final]:-${paths[2]:-$DEFAULT_FINAL_VIDEO}}}
DUPLICATES=${named[duplicates]:-${paths[3]:-$DEFAULT_DUPLICATES}}
for cmd in exiftool date stat touch find mv mkdir realpath mktemp; do command -v "$cmd" >/dev/null || { echo "Missing command: $cmd" >&2; exit 2; }; done
# Validate all roots before creating overlap markers or processing media.
for key in INPUT OUTPUT FINAL_IMAGES FINAL_VIDEO DUPLICATES; do
  path=${!key}
  [[ -d $path ]] || { echo "ERROR: missing root $key: $path" >&2; exit 2; }
  resolved=$(realpath -e -- "$path") || exit 2
  [[ $resolved != / ]] || exit 2
  printf -v "$key" '%s' "$resolved"
done
roots=("$INPUT" "$OUTPUT" "$DUPLICATES" "$FINAL_IMAGES" "$FINAL_VIDEO")
root_names=(INPUT OUTPUT DUPLICATES FINAL_IMAGES FINAL_VIDEO)
for ((i=0;i<5;i++)); do
  for ((j=i+1;j<5;j++)); do
    a=${roots[i]}; b=${roots[j]}
    [[ $a != "$b" && $a != "$b/"* && $b != "$a/"* ]] || { echo "ERROR: overlapping roots: $a / $b" >&2; exit 2; }
  done
done

marker_files=()
marker_names=()
marker_scan_file=""
index_dir=""
cleanup() {
  local marker
  for marker in "${marker_files[@]}"; do
    if rm -f -- "$marker"; then
      printf 'REMOVE OVERLAP MARKER: %s\n' "$marker"
    else
      printf 'ERROR: failed to remove overlap marker: %s\n' "$marker" >&2
    fi
  done
  if [[ -n $marker_scan_file ]]; then
    rm -f -- "$marker_scan_file" || printf 'ERROR: failed to remove marker scan file: %s\n' "$marker_scan_file" >&2
  fi
  if [[ -n $index_dir ]]; then
    rm -rf -- "$index_dir" || printf 'ERROR: failed to remove temporary index: %s\n' "$index_dir" >&2
  fi
}
trap cleanup EXIT

declare -A marker_owner=()
for ((i=0;i<5;i++)); do
  marker=$(mktemp -- "${roots[i]}/.smr-${root_names[i],,}.XXXXXXXX") || {
    echo "ERROR: cannot create temporary overlap marker for ${root_names[i]}: ${roots[i]}" >&2
    exit 2
  }
  marker_files+=("$marker")
  marker_names+=("${marker##*/}")
  marker_owner["${marker##*/}"]=$i
  printf 'CREATE OVERLAP MARKER: %s: %s\n' "${root_names[i]}" "$marker"
done
marker_scan_file=$(mktemp) || { echo 'ERROR: cannot create temporary marker scan file' >&2; exit 2; }

for ((i=0;i<5;i++)); do
  find_args=("${roots[i]}" -type f '(')
  first_marker=1
  for marker_name in "${marker_names[@]}"; do
    (( first_marker )) || find_args+=(-o)
    find_args+=(-name "$marker_name")
    first_marker=0
  done
  find_args+=(')' -print0)
  if ! find "${find_args[@]}" > "$marker_scan_file"; then
    echo "ERROR: failed to check overlap markers under ${root_names[i]}: ${roots[i]}" >&2
    exit 2
  fi
  while IFS= read -r -d '' found_marker; do
    marker_name=${found_marker##*/}
    owner=${marker_owner[$marker_name]}
    [[ ! -s $found_marker ]] || { echo "ERROR: overlap marker is not empty: $found_marker" >&2; exit 2; }
    if (( owner != i )); then
      printf 'ERROR: overlapping roots: %s (%s) contains the marker for %s (%s)\n' \
        "${root_names[i]}" "${roots[i]}" "${root_names[owner]}" "${roots[owner]}" >&2
      exit 2
    fi
  done < "$marker_scan_file"
done

for marker in "${marker_files[@]}"; do
  rm -f -- "$marker" || { echo "ERROR: failed to remove overlap marker: $marker" >&2; exit 2; }
  printf 'REMOVE OVERLAP MARKER: %s\n' "$marker"
done
marker_files=()
rm -f -- "$marker_scan_file" || { echo "ERROR: failed to remove marker scan file: $marker_scan_file" >&2; exit 2; }
marker_scan_file=""

printf 'CONFIG: %s\nUSE_FALLBACK: %s\n' "$CONFIG" "$USE_FALLBACK"
printf 'INPUT: %s\nOUTPUT: %s\nFINAL_IMAGES: %s\nFINAL_VIDEO: %s\nDUPLICATES: %s\n' "$INPUT" "$OUTPUT" "$FINAL_IMAGES" "$FINAL_VIDEO" "$DUPLICATES"
if (( DRY_RUN )); then echo 'MODE: DRY-RUN'; else echo 'MODE: LIVE'; fi

log() { printf '%s\n' "$*"; }
# Determine how to interpret QuickTime fields for this source file.
quicktime_mode() {
  local f=${1,,} key
  for key in "${QUICKTIME_PRIORITY[@]}"; do
    if [[ $f == *"$key"* ]]; then
      printf '%s' "${QUICKTIME_BY_PATH[$key]}"; return
    fi
  done
  printf '%s' "$QUICKTIME_DEFAULT"
}
# Return first valid ExifTool date as YYYY_MM_DD HH_MM_SS.
# Only QuickTime-family dates are timezone-converted; EXIF dates are left alone.
read_date() {
  local file=$1 tag raw api_opt
  shift
  for tag in "$@"; do
    api_opt=0
    if [[ $tag == CreateDate || $tag == MediaCreateDate ]] && [[ $(file_type "$file") == video ]]; then
      [[ $(quicktime_mode "$file") == utc ]] && api_opt=1
    fi
    raw=$(exiftool -api "QuickTimeUTC=$api_opt" -s3 -d '%Y_%m_%d %H_%M_%S' "-$tag" -- "$file" 2>/dev/null | head -n 1)
    if [[ $raw =~ ^[0-9]{4}_[0-9]{2}_[0-9]{2}[[:space:]][0-9]{2}_[0-9]{2}_[0-9]{2}$ ]]; then
      if date -d "${raw:0:4}-${raw:5:2}-${raw:8:2} ${raw:11:2}:${raw:14:2}:${raw:17:2}" '+%Y%m%d%H%M%S' >/dev/null 2>&1; then
        printf '%s' "$raw"; return 0
      fi
    fi
  done
  return 1
}
file_birth_date() {
  local f=$1 epoch
  epoch=$(stat -c '%W' -- "$f") || return 1
  if [[ $epoch =~ ^[0-9]+$ ]] && (( epoch > 0 )); then
    date -d "@$epoch" '+%Y_%m_%d %H_%M_%S'; return
  fi
  # Filesystems without birth time: use modification time, with a warning.
  log "WARN: birth time unavailable, using mtime: $f" >&2
  date -r "$f" '+%Y_%m_%d %H_%M_%S'
}
file_type() {
  local f=${1,,}
  case "$f" in
    *.jpg|*.jpeg|*.png|*.heic|*.heif|*.tif|*.tiff|*.webp|*.gif|*.bmp|*.dng|*.cr2|*.cr3|*.nef|*.arw|*.pef|*.raf) printf images; return;;
    *.mp4|*.mov|*.avi|*.mkv|*.mts|*.m2ts|*.3gp|*.webm|*.mpg|*.mpeg|*.wmv) printf video; return;;
  esac
  return 1
}
valid_named_date() {
  local name=$1 stamp
  [[ $name =~ ^(20[0-9]{2})_([0-9]{2})_([0-9]{2})[[:space:]]([0-9]{2})_([0-9]{2})_([0-9]{2})_ ]] || return 1
  stamp="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} ${BASH_REMATCH[4]}:${BASH_REMATCH[5]}:${BASH_REMATCH[6]}"
  date -d "$stamp" >/dev/null 2>&1
}
model_for() {
  local f=$1 model key
  model=$(exiftool -api QuickTimeUTC=1 -s3 -Model -- "$f" 2>/dev/null | head -n 1)
  if [[ -z $model ]] && (( USE_FALLBACK )); then
    for key in "${CAMERA_PRIORITY[@]}"; do
      if [[ ${f,,} == *"$key"* ]]; then model=${CAMERA_BY_PATH[$key]}; break; fi
    done
  fi
  [[ -n $model ]] || model='UnknownCamera'
  model=${model//$'\n'/ }; model=${model//$'\r'/ }
  model=${model//\//-}; model=${model//\\/-}
  model=${model//:/-}
  model=${model//\*/-}; model=${model//\?/-}
  model=${model//\"/}; model=${model//\</-}; model=${model//\>/-}; model=${model//\|/-}
  printf '%s' "$model"
}
# Build indexes before processing; fail closed if traversal fails.
declare -A final_images=() final_video=() planned=()
index_dir=$(mktemp -d) || exit 2
for kind in images video; do
  if [[ $kind == images ]]; then root=$FINAL_IMAGES; else root=$FINAL_VIDEO; fi
  log "INDEX FINAL $kind: $root"
  find "$root" \( -type f -o -type l \) -print0 > "$index_dir/$kind" || { log "ERROR: FINAL index failed: $root"; exit 2; }
  count=0
  while IFS= read -r -d '' item; do
    key=${item##*/}; key=${key,,}
    if [[ $kind == images ]]; then final_images["$key"]=$item; else final_video["$key"]=$item; fi
    ((count+=1))
  done < "$index_dir/$kind"
  log "INDEX FINAL $kind: $count entries"
done
find "$INPUT" -type f -print0 > "$index_dir/input" || { log 'ERROR: INPUT scan failed'; exit 2; }

# Collision layout: DUPLICATES/<output-root-name>_2/images/... ; then _3, etc.
output_label=$(basename "$OUTPUT")
place_file() {
  local src=$1 rel=$2 target alt n=2 key hit
  target="$OUTPUT/$rel"
  key=${rel##*/}; key=${key,,}
  if [[ $rel == images/* ]]; then hit=${final_images[$key]-}; else hit=${final_video[$key]-}; fi
  [[ -z $hit ]] || log "FINAL MATCH: $hit"
  if [[ -e $target || -L $target || -n $hit || -n ${planned[$target]-} ]]; then
    while :; do
      alt="$DUPLICATES/${output_label}_$n/$rel"
      if [[ ! -e $alt && ! -L $alt && -z ${planned[$alt]-} ]]; then target=$alt; break; fi
      ((n+=1))
    done
    log "COLLISION -> $target"
  fi
  if (( DRY_RUN )); then planned["$target"]=1; log "DRY-RUN MOVE: $src -> $target"; return 0; fi
  mkdir -p -- "$(dirname "$target")" || return 1
  # GNU mv -n avoids overwriting if something appeared after the check.
  mv -n -- "$src" "$target" || return 1
  [[ ! -e $src && ! -L $src ]] || { log "ERROR: source remains after move: $src" >&2; return 1; }
  log "MOVED: $target"
}

processed=0; skipped=0; failed=0
while IFS= read -r -d '' file; do
  [[ -f $file && ! -L $file ]] || continue
  name=${file##*/}
  type=$(file_type "$file") || { log "SKIP unsupported: $file"; ((skipped+=1)); continue; }
  if [[ $type == video ]]; then
    matched=0
    for key in "${QUICKTIME_PRIORITY[@]}"; do
      if [[ ${file,,} == *"$key"* ]]; then matched=1; break; fi
    done
    if (( ! matched )); then log "WARN: unknown video timezone policy (default=$QUICKTIME_DEFAULT): $file" >&2; fi
  fi
  # First attempt to set filesystem access and modification time based on EXIF.
  # Never change filesystem birth/creation time.
  fsdate=$(read_date "$file" DateTimeOriginal CreateDate) || { (( USE_FALLBACK )) && fsdate=$(file_birth_date "$file"); } || { log "ERROR date: $file" >&2; ((failed+=1)); continue; }
  if [[ ! $fsdate =~ ^20[0-9]{2}_ ]]; then
    log "SKIP date outside 2000-2099: $file" >&2; ((skipped+=1)); continue
  fi
  if valid_named_date "$name"; then
    newname=$name
  else
    naming_date=$(read_date "$file" DateTimeOriginal CreateDate MediaCreateDate) || { (( USE_FALLBACK )) && naming_date=$(file_birth_date "$file"); } || { log "ERROR naming date: $file" >&2; ((failed+=1)); continue; }
    model=$(model_for "$file")
    if [[ $type == images ]]; then prefix=IMG; else prefix=VID; fi
    if [[ $name != 20* || ${name^^} == *"$prefix"* ]]; then
      newname="${naming_date}_${model}_${name}"
    else
      newname="${naming_date}_${model}_${prefix}_${name}"
    fi
  fi
  # Parse the generated or existing filename date for the destination folders.
  if [[ $newname =~ ^(20[0-9]{2})_([0-9]{2})_([0-9]{2})[[:space:]] ]]; then
    year=${BASH_REMATCH[1]}; month=${BASH_REMATCH[2]}; day=${BASH_REMATCH[3]}
  else
    log "SKIP date outside 2000-2099 or invalid name: $file" >&2; ((skipped+=1)); continue
  fi
  rel="$type/$year/${month}_${day}/$newname"
  if (( DRY_RUN )); then
    log "DRY-RUN TIMESTAMPS (atime, mtime): $file -> $fsdate"
  else
    stamp="${fsdate:0:4}-${fsdate:5:2}-${fsdate:8:2} ${fsdate:11:2}:${fsdate:14:2}:${fsdate:17:2}"
    epoch=$(date -d "$stamp" +%s) || { log "ERROR epoch conversion: $file" >&2; ((failed+=1)); continue; }
    touch -a -m -d "@$epoch" -- "$file" || { log "ERROR touch: $file" >&2; ((failed+=1)); continue; }
    log "TIMESTAMPS (atime, mtime): $file -> $fsdate (epoch=$epoch)"
  fi
  if place_file "$file" "$rel"; then ((processed+=1)); else ((failed+=1)); fi
done < "$index_dir/input"
log "SUMMARY processed=$processed skipped=$skipped failed=$failed dry_run=$DRY_RUN"
(( failed == 0 ))
