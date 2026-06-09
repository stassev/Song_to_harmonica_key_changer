#!/usr/bin/env bash
set -euo pipefail

# song_to_harmonica_key_changer.sh — transpose a song to the key of a diatonic
# harmonica you own (and optionally retune it to concert pitch) so it can be
# played along with using only blow/draw notes, without bending.
#
# Copyright (C) 2026 Svetlin Tassev
#
# This program is free software: you can redistribute it and/or modify it under
# the terms of the GNU General Public License as published by the Free Software
# Foundation, either version 3 of the License, or (at your option) any later
# version.
#
# This program is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
# FOR A PARTICULAR PURPOSE.  See the GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License along with
# this program.  If not, see <https://www.gnu.org/licenses/>.
#
# Theory: a diatonic harmonica in key K plays the 7 notes of the K major scale.
# What matters for playability is therefore only that 7-note *collection*, not
# whether the song is labelled major or minor. A major key and its relative
# minor share one collection (e.g. C major == A minor == the piano white keys),
# so we identify every key by its relative-major root and align those. The shift
# is then the shortest cyclic distance (in semitones) between the two roots.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
TUNE_PY="$SCRIPT_DIR/estimate_tuning.py"

# Defaults (overridable on the command line)
TUNE="on"            # on = retune to A=440 before key detection; off = skip
FORMAT="mp3"         # output audio format / file extension
OUT_DIR=""           # empty = write beside each input file

# Tuning heuristics (tunable)
DEADZONE_CENTS=4     # |offset| below this is treated as in-tune (no nudge)
MIN_STRENGTH=1.5     # histogram peak/mean below this = estimate too weak to trust

# File extensions treated as audio when an input FOLDER is processed
AUDIO_EXTS=(mp3 wav flac m4a mp4 aac ogg oga opus wma aif aiff alac ape wv)

usage() {
  cat >&2 <<'EOF'
Usage: song_to_harmonica_key_changer.sh [options] INPUT KEY[,KEY...]

INPUT is one of:
  - a single audio file of any type ffmpeg can read (mp3, flac, m4a, opus, ...)
  - a folder: every audio file directly inside it is processed
  - a glob, which may include a folder path, e.g. "music/Artist*_B_Side.mp3"
    (quote it so the shell passes it through; matches are NOT recursive)
Files this tool already produced (named *-harp_*) are skipped in batch runs.

For each harmonica KEY listed, the smallest cyclic pitch shift (in semitones)
that makes the song playable on that diatonic harp is found; the harp needing
the smallest shift wins and the song is rendered to a new file named after it.

Options:
  -t, --tune on|off    correct a constant global detune to concert pitch (A=440)
                       before detecting the key, then fold that correction into
                       the final shift. Default: on. Use off to assume A=440.
      --no-tune        alias for -t off
  -f, --format EXT     output audio format / extension (default: mp3)
  -o, --out-dir DIR    write all outputs to DIR (default: beside each input)
  -h, --help           show this help

KEY notation:
  Major (harmonica keys are normally major):  C Db D Eb E F Gb G Ab A Bb B
                          sharps accepted too:  C#, F#, ...   (and Cmaj/CMajor)
  Minor (lowercase, or add m / min / minor):   am  Am  Cm   /   c  eb  ...

Only the diatonic note-set matters: a song in A minor needs ZERO shift to play
on a C harp. Octave, range, and stray accidentals in the song are ignored.

Tuning (-t / --tune):  a real harmonica is tuned to concert pitch (A=440), so a
recording that sits slightly sharp or flat will clash with it. The global
tuning offset is estimated and folded into the SAME pitch shift (one pass, no
extra processing). This corrects a CONSTANT global offset (e.g. A=432 masters,
tape/varispeed). It does not fix pitch that drifts through a song, or
non-equal-temperament tunings.

Examples:
  song_to_harmonica_key_changer.sh song.flac C
  song_to_harmonica_key_changer.sh song.mp3 C,A,G,F        # best of four harps
  song_to_harmonica_key_changer.sh "*.opus" A,C,G,D        # every opus here
  song_to_harmonica_key_changer.sh ./albums A,C,G,D        # a whole folder
  song_to_harmonica_key_changer.sh "music/Live*_B_Side.m4a" C   # path-qualified glob
  song_to_harmonica_key_changer.sh -f flac -o out song.mp3 C    # flac into out/
  song_to_harmonica_key_changer.sh --no-tune song.wav C    # skip retuning
EOF
  exit 1
}

# parse_key RAW -> echoes "PC QUALITY" (PC 0-11, QUALITY maj|min); returns 1 on bad input
parse_key() {
  local raw="$1"
  local k="${raw//[[:space:]]/}"
  [[ -n "$k" ]] || { echo "empty key" >&2; return 1; }

  local first="${k:0:1}" rest="${k:1}" pc quality
  case "$first" in
    C|c) pc=0  ;;
    D|d) pc=2  ;;
    E|e) pc=4  ;;
    F|f) pc=5  ;;
    G|g) pc=7  ;;
    A|a) pc=9  ;;
    B|b) pc=11 ;;
    *) echo "Unrecognized key: $raw" >&2; return 1 ;;
  esac

  # lowercase letter => minor by default; uppercase => major (explicit words override)
  if [[ "$first" == [a-g] ]]; then quality="min"; else quality="maj"; fi

  # leading accidentals: a b/#/unicode here is always an accidental, since no
  # quality word starts with those characters.
  while [[ -n "$rest" ]]; do
    case "${rest:0:1}" in
      '#'|'♯') pc=$(( (pc + 1)  % 12 )); rest="${rest:1}" ;;
      b|B|'♭') pc=$(( (pc + 11) % 12 )); rest="${rest:1}" ;;
      *) break ;;
    esac
  done

  # remaining text (if any) is a quality word
  if   [[ "$rest" == "m" ]]; then quality="min"
  elif [[ "$rest" == "M" ]]; then quality="maj"
  else
    case "${rest,,}" in
      "")        : ;;
      min|minor) quality="min" ;;
      maj|major) quality="maj" ;;
      *) echo "Unrecognized key suffix in: $raw" >&2; return 1 ;;
    esac
  fi

  echo "$pc $quality"
}

# collection_id PC QUALITY -> relative-major root (the diatonic note-set identity)
collection_id() {
  if [[ "$2" == "min" ]]; then echo $(( ($1 + 3) % 12 )); else echo "$1"; fi
}

# shortest_shift SRC TGT -> signed semitones in (-6..6] with least magnitude
shortest_shift() {
  local d=$(( ( ($2 - $1) % 12 + 12 ) % 12 ))
  if (( d > 6 )); then d=$(( d - 12 )); fi
  echo "$d"
}

pc_name() { local n=(C Db D Eb E F Gb G Ab A Bb B); echo "${n[$1]}"; }

key_label() { local n; n="$(pc_name "$1")"; if [[ "$2" == "min" ]]; then n="${n}m"; fi; echo "$n"; }

fmt_shift() {
  if   (( $1 > 0 )); then printf '+%d semitone(s) (up)'  "$1"
  elif (( $1 < 0 )); then printf '%d semitone(s) (down)' "$1"
  else                    printf '0 (no shift)'
  fi
}

# encode_to SRC OUT  -> write SRC to OUT in the chosen output FORMAT (global)
encode_to() {
  case "$FORMAT" in
    mp3) ffmpeg -y -i "$1" -codec:a libmp3lame -q:a 2 "$2" >/dev/null 2>&1 ;;
    *)   ffmpeg -y -i "$1" "$2" >/dev/null 2>&1 ;;
  esac
}

# render IN INT_SHIFT CORR_ST OUT
#   Applies (INT_SHIFT + CORR_ST) semitones to IN in a SINGLE rubberband pass.
#   IN is always the pristine ORIGINAL file: the tuning-corrected audio built for
#   key detection is analysis-only and is never fed here, so the CORR_ST nudge is
#   applied exactly once (no double counting).
render() {
  local in="$1" sh="$2" corr="$3" out="$4"
  local total
  total="$(awk -v s="$sh" -v c="$corr" 'BEGIN{printf "%.4f", s + c}')"
  if awk -v t="$total" 'BEGIN{exit !((t<0?-t:t) < 0.001)}'; then
    encode_to "$in" "$out"
  else
    local tmpwav shiftedwav
    tmpwav="$(mktemp --suffix=.wav)"
    shiftedwav="${tmpwav%.wav}-shifted.wav"
    ffmpeg -y -i "$in" "$tmpwav" >/dev/null 2>&1
    rubberband -t 1.0 -p "$total" "$tmpwav" "$shiftedwav" >/dev/null 2>&1
    encode_to "$shiftedwav" "$out"
    rm -f "$tmpwav" "$shiftedwav"
  fi
}

# rm_tmp PATHS... -> remove any non-empty temp paths (set -e safe)
rm_tmp() { local p; for p in "$@"; do if [[ -n "$p" ]]; then rm -f "$p"; fi; done; return 0; }

# tuning_significant CENTS STRENGTH -> exit 0 if a correction is worth applying
tuning_significant() {
  awk -v c="$1" -v s="$2" -v dz="$DEADZONE_CENTS" -v ms="$MIN_STRENGTH" \
    'BEGIN { ac = (c<0)?-c:c; exit !(ac >= dz && s >= ms) }'
}

# print_tuning_report CENTS STRENGTH SIG -> the human-readable "Tuning:" line
print_tuning_report() {
  if [[ "$TUNE" == off ]]; then
    echo "Tuning:    correction OFF (assuming A=440)"
    return 0
  fi
  awk -v c="$1" -v s="$2" -v sig="$3" -v dz="$DEADZONE_CENTS" -v ms="$MIN_STRENGTH" 'BEGIN {
    a   = 440.0 * exp(log(2.0) * c / 1200.0)
    ac  = (c < 0) ? -c : c
    dir = (c > 0) ? "sharp" : ((c < 0) ? "flat" : "exact")
    if (sig == 1)
      printf "Tuning:    %+.1f cents %s  (A=%.1f Hz, strength %.1f)  ->  correcting %+.2f st to reach A440\n", c, dir, a, s, -c/100.0
    else if (ac < dz)
      printf "Tuning:    %+.1f cents (within +/-%g c deadzone, strength %.1f)  ->  no correction\n", c, dz, s
    else
      printf "Tuning:    %+.1f cents but estimate too weak (strength %.1f < %g)  ->  no correction\n", c, s, ms
  }'
}

# Allow sourcing the helpers for testing without running the tool.
if [[ "${SHIFT_LIB:-}" == 1 ]]; then return 0; fi

# Uses globals: nh, HLABEL[], HCOLL[], TUNE, TUNE_PY, FORMAT, OUT_DIR, DEADZONE_CENTS, MIN_STRENGTH
process_file() {
  local f="$1"
  local src_out src_raw src_pc src_q src_coll j s
  local cents=0 strength=0 corr_st=0 sig=0
  local analysiswav="" correctedwav="" keysrc="$f"

  # ---- estimate the global tuning offset and (if real) retune for keyfinding ----
  if [[ "$TUNE" == on ]]; then
    analysiswav="$(mktemp --suffix=.wav)"
    if ffmpeg -y -i "$f" -ac 1 -ar 22050 "$analysiswav" >/dev/null 2>&1 \
       && read -r cents strength < <(python3 "$TUNE_PY" "$analysiswav" 2>/dev/null) \
       && [[ -n "$cents" ]]; then
      if tuning_significant "$cents" "$strength"; then
        sig=1
        corr_st="$(awk -v c="$cents" 'BEGIN{printf "%.4f", -c/100.0}')"
        correctedwav="$(mktemp --suffix=.wav)"
        if rubberband -t 1.0 -p "$corr_st" "$analysiswav" "$correctedwav" >/dev/null 2>&1; then
          keysrc="$correctedwav"
        else
          echo "[$f] retune for analysis failed - detecting key on the original instead" >&2
          keysrc="$f"
        fi
      fi
    else
      echo "[$f] tuning analysis failed - continuing without correction" >&2
      cents=0; strength=0; corr_st=0; sig=0
    fi
  fi

  # ---- detect key ----
  src_out="$(keyfinder-cli "$keysrc" 2>/dev/null || true)"
  src_raw="${src_out%%$'\n'*}"; src_raw="${src_raw//$'\r'/}"
  if [[ -z "$src_raw" || "$src_raw" == "Silence" ]]; then
    echo "[$f] could not detect a key (keyfinder: '${src_raw:-empty}') - skipping" >&2
    rm_tmp "$analysiswav" "$correctedwav"
    return
  fi
  if ! read -r src_pc src_q < <(parse_key "$src_raw" 2>/dev/null); then
    echo "[$f] could not parse detected key '$src_raw' - skipping" >&2
    rm_tmp "$analysiswav" "$correctedwav"
    return
  fi
  src_coll="$(collection_id "$src_pc" "$src_q")"
  rm_tmp "$analysiswav" "$correctedwav"

  echo "=== $f ==="
  print_tuning_report "$cents" "$strength" "$sig"
  local keynote=""
  if [[ "$sig" == 1 ]]; then keynote="  [key detected on tuning-corrected audio]"; fi
  echo "Song key:  $(key_label "$src_pc" "$src_q")  (uses the $(pc_name "$src_coll") major note-set)$keynote"

  # shift for each harp + smallest magnitude
  local -a S M
  local best_mag=99
  for ((j=0; j<nh; j++)); do
    s="$(shortest_shift "$src_coll" "${HCOLL[j]}")"
    S[j]="$s"; M[j]="${s#-}"
    if (( ${M[j]} < best_mag )); then best_mag=${M[j]}; fi
  done

  echo "Harmonica options (key shift; tuning correction is applied on top):"
  for ((j=0; j<nh; j++)); do
    local mark="  "; if (( ${M[j]} == best_mag )); then mark="=>"; fi
    printf '  %s %-4s harp:  %s\n' "$mark" "${HLABEL[j]}" "$(fmt_shift "${S[j]}")"
  done

  # group winners by exact (signed) shift: harps sharing a shift share one file
  local -a gshift=() glabels=()
  local k found
  for ((j=0; j<nh; j++)); do
    if (( ${M[j]} == best_mag )); then
      found=-1
      for ((k=0; k<${#gshift[@]}; k++)); do
        if [[ "${gshift[k]}" == "${S[j]}" ]]; then found=$k; break; fi
      done
      if (( found >= 0 )); then
        glabels[found]="${glabels[found]}_${HLABEL[j]}"
      else
        gshift+=("${S[j]}"); glabels+=("${HLABEL[j]}")
      fi
    fi
  done

  local ng=${#gshift[@]}
  if (( ng > 1 )); then
    echo "Tie: ${ng} equally-good options need different shifts - rendering one file each."
  fi

  # build output paths (default: beside the input; or into OUT_DIR if given)
  local indir bn stem destdir outfile g
  indir="$(dirname "$f")"; bn="$(basename "$f")"; stem="${bn%.*}"
  destdir="${OUT_DIR:-$indir}"
  for ((g=0; g<ng; g++)); do
    if (( ${gshift[g]} == 0 )); then
      outfile="${destdir}/${stem}-harp_${glabels[g]}_original.${FORMAT}"
    else
      outfile="${destdir}/${stem}-harp_${glabels[g]}.${FORMAT}"
    fi
    render "$f" "${gshift[g]}" "$corr_st" "$outfile" || true
    if [[ -s "$outfile" ]]; then
      echo "Wrote: $outfile"
      awk -v lbl="${glabels[g]}" -v s="${gshift[g]}" -v c="$corr_st" 'BEGIN{
        printf "       %s harp:  key %+d st  +  tuning %+.2f st  =  %+.2f st applied\n", lbl, s, c, s + c
      }'
    else
      echo "[$f] failed to render $outfile (is -f '$FORMAT' a format ffmpeg can write?)" >&2
    fi
  done
  echo
}

# ---- args ---------------------------------------------------------------
# leading options first, then INPUT, then one or more harmonica KEYs
while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--tune)    [[ $# -ge 2 ]] || usage; TUNE="$2"; shift 2 ;;
    --tune=*)     TUNE="${1#*=}"; shift ;;
    --no-tune)    TUNE="off"; shift ;;
    -f|--format)  [[ $# -ge 2 ]] || usage; FORMAT="$2"; shift 2 ;;
    --format=*)   FORMAT="${1#*=}"; shift ;;
    -o|--out-dir) [[ $# -ge 2 ]] || usage; OUT_DIR="$2"; shift 2 ;;
    --out-dir=*)  OUT_DIR="${1#*=}"; shift ;;
    -h|--help)    usage ;;
    --)           shift; break ;;
    -*)           echo "Unknown option: $1" >&2; usage ;;
    *)            break ;;
  esac
done

TUNE="${TUNE,,}"
case "$TUNE" in
  on|pre) TUNE="on" ;;
  off)    TUNE="off" ;;
  *) echo "Invalid --tune value: '$TUNE' (use on or off)" >&2; exit 1 ;;
esac
FORMAT="${FORMAT#.}"; FORMAT="${FORMAT,,}"
[[ -n "$FORMAT" ]] || { echo "Empty --format value" >&2; exit 1; }
OUT_DIR="${OUT_DIR%/}"

[[ $# -ge 2 ]] || usage
pattern="$1"; shift

# ---- deps ---------------------------------------------------------------
for tool in keyfinder-cli rubberband ffmpeg; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Required tool not found: $tool" >&2; exit 1; }
done
if [[ "$TUNE" == on ]]; then
  command -v python3 >/dev/null 2>&1 || { echo "Required tool not found: python3 (needed for tuning; use -t off to disable)" >&2; exit 1; }
  [[ -f "$TUNE_PY" ]] || { echo "Tuning helper not found: $TUNE_PY (use -t off to disable)" >&2; exit 1; }
  python3 -c 'import numpy, scipy.io.wavfile' 2>/dev/null || { echo "Tuning needs Python numpy+scipy (use -t off to disable)" >&2; exit 1; }
fi
if [[ -n "$OUT_DIR" ]]; then
  if [[ -e "$OUT_DIR" && ! -d "$OUT_DIR" ]]; then echo "Output path is not a directory: $OUT_DIR" >&2; exit 1; fi
  mkdir -p "$OUT_DIR" || { echo "Cannot create output dir: $OUT_DIR" >&2; exit 1; }
fi

# remaining args are harmonica keys; accept comma and/or space separated
keys_str="$*"; keys_str="${keys_str//,/ }"
read -r -a harps <<< "$keys_str"
[[ ${#harps[@]} -ge 1 ]] || usage

# parse harmonica keys once (their note-set is the same for every song)
declare -a HLABEL HCOLL
for h in "${harps[@]}"; do
  if ! read -r pc q < <(parse_key "$h" 2>/dev/null); then
    echo "(skipping unrecognized harmonica key: $h)" >&2
    continue
  fi
  HLABEL+=("$(key_label "$pc" "$q")")
  HCOLL+=("$(collection_id "$pc" "$q")")
done
nh=${#HLABEL[@]}
(( nh >= 1 )) || { echo "No valid harmonica keys given." >&2; exit 1; }

# ---- build the file list: folder | glob (maybe path-qualified) | single file
declare -a files=()
batch=0
if [[ -d "$pattern" ]]; then
  batch=1
  shopt -s nullglob nocaseglob
  for ext in "${AUDIO_EXTS[@]}"; do files+=( "${pattern%/}"/*."$ext" ); done
  shopt -u nullglob nocaseglob
  (( ${#files[@]} > 0 )) || { echo "No audio files in folder: $pattern" >&2; exit 1; }
else
  is_glob=0
  case "$pattern" in *'*'*|*'?'*|*'['*) is_glob=1 ;; esac
  if (( is_glob )); then
    batch=1
    shopt -s nullglob
    oldifs="$IFS"; IFS=
    files=( $pattern )          # pathname expansion only (may include a folder/ prefix)
    IFS="$oldifs"
    shopt -u nullglob
    (( ${#files[@]} > 0 )) || { echo "No files match: $pattern" >&2; exit 1; }
  else
    [[ -f "$pattern" ]] || { echo "Input not found: $pattern" >&2; exit 1; }
    files=( "$pattern" )
  fi
fi

# ---- process each file --------------------------------------------------
for f in "${files[@]}"; do
  [[ -f "$f" ]] || { echo "(skipping, not a file: $f)" >&2; continue; }
  if (( batch )) && [[ "$(basename "$f")" == *-harp_* ]]; then
    echo "(skipping previously changed file: $f)" >&2
    continue
  fi
  process_file "$f"
done
