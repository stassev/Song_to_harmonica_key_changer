# song_to_harmonica_key_changer

Transpose any song into the key of a diatonic harmonica you own — and, by
default, retune the recording to concert pitch (A=440) so it matches a real,
in-tune harp. The result is a new audio file you can play along with.

## Why this is useful (especially for beginners)

A diatonic harmonica is built to play **one major scale** — the 7 notes of its
key. A player who has not yet learned **bending** (or overblowing) can only
reliably sound the notes that are physically on the harp. So to play along with
a recording, the song needs to be in a key whose notes line up with your harp.
If it isn't, you keep reaching for notes that simply aren't there.

This tool removes that obstacle:

1. It detects the song's key.
2. It finds the **smallest pitch shift** that moves the song into a key matching
   one of *your* harps, so the song's notes fall on your harp's blow/draw notes
   (playable in **first position** / "straight harp", no bending required).
3. Among the harps you list, it picks the one needing the least shift (least
   audio degradation) and renders that version.
4. It corrects a constant tuning offset so the track agrees with an in-tune
   (A=440) harmonica.

Put on the generated track, pick up the matching harp, and play using only blow
and draw.

## What it does right

- **Note-set (relative-major) matching.** What matters for playability is the
  7-note *collection*, not the major/minor label. A song in A minor and a song
  in C major use the same notes (the piano white keys), so both are playable on
  a **C** harp with *zero* shift. The tool aligns songs by their relative-major
  root, which is the musically correct notion of "playable on this harp."
- **Minimal, best-harp shift.** It transposes by the shortest cyclic distance
  and chooses the best of the harps you actually own — less pitch-shifting means
  fewer artifacts.
- **One-pass pitch shift.** Key transposition and tuning correction are combined
  into a *single* Rubber Band pass, so the time-stretch artifacts are not
  compounded. The tuning correction is applied to the pristine original exactly
  once — the tuning-corrected copy made for key detection is analysis-only and
  is never re-shifted.
- **Robust tuning estimate.** The detune is measured from the *whole* spectrum
  (every strong peak across the track, histogrammed against the equal-tempered
  grid), not from one guessed note — so it is stable on real, polyphonic music.

## How it works

```
song ──▶ [estimate global detune] ──▶ [retune to A=440] ──▶ [detect key]
                                                                  │
                       ┌──────────────────────────────────────────┘
                       ▼
         [pick harp needing smallest shift] ──▶ [one Rubber Band pass:
                 key shift + tuning nudge] ──▶ new audio file
```

- **Key detection:** `keyfinder-cli`.
- **Tuning estimate:** `estimate_tuning.py` (NumPy/SciPy). It slides an FFT over
  the signal, finds spectral peaks, measures how far each sits from the nearest
  equal-tempered semitone, and takes the energy-weighted modal deviation in
  cents. Positive = sharp (above A=440). A small dead-zone and a confidence
  ("strength") check keep it from nudging songs that are already in tune.
- **Pitch shift / render:** `rubberband` for the shift, `ffmpeg` for decode and
  encode.

## Requirements

- [`keyfinder-cli`](https://github.com/EvanPurkhiser/keyfinder-cli)
- [`rubberband`](https://breakfastquay.com/rubberband/) (the `rubberband` CLI)
- [`ffmpeg`](https://ffmpeg.org/)
- `python3` with `numpy` and `scipy` (only needed when tuning correction is on)

On most Linux distributions these are all available from the package manager;
`numpy`/`scipy` install with `pip install numpy scipy`.

## Install

Clone the repository and make the tool executable; keep `estimate_tuning.py`
next to it (the script looks for the helper in its own directory).

```sh
git clone <your-repo-url>
cd song_to_harmonica_key_changer
chmod +x song_to_harmonica_key_changer.sh estimate_tuning.py
# optional: put it on your PATH
ln -s "$PWD/song_to_harmonica_key_changer.sh" ~/.local/bin/song_to_harmonica_key_changer.sh
```

## Usage

```
song_to_harmonica_key_changer.sh [options] INPUT KEY[,KEY...]
```

`INPUT` may be:

- a single audio file of any type `ffmpeg` can read (mp3, flac, m4a, opus, wav, …);
- a **folder** — every audio file directly inside it is processed;
- a **glob**, optionally including a folder path, e.g. `"music/Artist*_B_Side.mp3"`
  (quote it so the shell passes it through; matches are **not** recursive).

`KEY` is one or more harmonica keys (comma- or space-separated). The harp needing
the smallest shift wins; ties render one file each.

### Options

| Option | Description | Default |
| --- | --- | --- |
| `-t, --tune on\|off` | Correct a constant global detune to A=440 before key detection, and fold that correction into the final shift. | `on` |
| `--no-tune` | Alias for `-t off` (assume the recording is already at A=440). | |
| `-f, --format EXT` | Output audio format / file extension. | `mp3` |
| `-o, --out-dir DIR` | Write all outputs to `DIR`. | beside each input |
| `-h, --help` | Show help. | |

### Key notation

- **Major** (harmonica keys are normally major): `C Db D Eb E F Gb G Ab A Bb B`
  (sharps such as `C#`, `F#` and words like `Cmaj`/`CMajor` are accepted too).
- **Minor** (lowercase, or add `m` / `min` / `minor`): `am`, `Am`, `Cm`, `c`, `eb`, …

Because only the diatonic note-set matters, a song in A minor needs **zero**
shift to play on a C harp.

### Examples

```sh
# Best of four harmonicas for one song
song_to_harmonica_key_changer.sh song.mp3 C,A,G,F

# Every .opus in the current folder, choosing among four harps
song_to_harmonica_key_changer.sh "*.opus" A,C,G,D

# A whole folder of albums
song_to_harmonica_key_changer.sh ./albums A,C,G,D

# A path-qualified glob; outputs land next to the matched files
song_to_harmonica_key_changer.sh "music/Live*_B_Side.m4a" C

# Output FLAC into an out/ directory
song_to_harmonica_key_changer.sh -f flac -o out song.mp3 C

# Skip retuning (assume the recording is already at A=440)
song_to_harmonica_key_changer.sh --no-tune song.wav C
```

### Output

For each chosen harp the tool writes, next to the input (or into `--out-dir`):

```
<song>-harp_<KEY>.<ext>            # transposed onto that harp
<song>-harp_<KEY>_original.<ext>   # when no key shift is needed
```

Harps that need the same shift are grouped into one file
(`<song>-harp_C_A.<ext>`). Files the tool produced (named `*-harp_*`) are
skipped on later batch runs, so re-running a folder is safe.

## Limitations / weaknesses

These are real and worth understanding before you rely on the output:

- **No range check.** A diatonic harp spans only about three octaves, and its
  lowest and highest registers are missing some scale degrees. The tool matches
  the *note-set* but does **not** check whether a song's melody actually fits the
  harp's range, nor does it choose an octave. Parts of a song may fall outside
  what the harp can reach.
- **Bending/overblows are assumed *not* used, so accidentals are ignored.** The
  tool only matches the **7 diatonic notes** of the detected key. Any note in the
  song outside that scale — accidentals (sharps/flats), chromatic passing tones,
  bluesy notes — cannot be played on the harp without bending or overblowing, and
  the tool neither warns about them nor counts them. Songs that stay on the major
  (or natural-minor) scale work best; chromatic or heavily blues-inflected songs
  will have notes you simply cannot hit.
- **Only a constant, global tuning offset is corrected.** This handles
  recordings that are uniformly off — e.g. mastered at A=432, or tape/varispeed
  drift. It does **not** fix pitch that drifts over the course of a song, vibrato,
  or non-equal-temperament tunings.
- **Key detection is only as good as `keyfinder-cli`.** Modulating songs,
  ambiguous tonality, or very short/noisy material may be mis-detected, and
  everything downstream depends on that single guess.
- **First-position assumption.** The tool aligns the song to the harp's native
  major scale (i.e. "straight harp" / first position). It does not plan for
  cross-harp (second position) or other positions experienced players use; if you
  intend to play in another position, choose your harp keys accordingly.

## License

GNU General Public License v3.0 or later. See [LICENSE](LICENSE).

Copyright (C) 2026 Svetlin Tassev.

## Author

Svetlin Tassev
