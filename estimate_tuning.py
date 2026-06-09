#!/usr/bin/env python3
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
"""Estimate the global tuning offset of an audio file, in cents.

Method (the robust version of "find the peak near a note"): take the whole
signal, slide an FFT over it, and at every frame pick the strong spectral
peaks. Each peak is some real frequency; measure how far it sits from the
*nearest* equal-tempered semitone, in cents, and drop that into an
energy-weighted histogram folded to [-50, +50) cents. Averaging the deviation
of every note and harmonic across the whole track is what makes the estimate
stable, where betting on one expected note frequency would not be.

Sign convention: positive cents = the recording is SHARP of A440 (sits above
concert pitch), so it must be shifted DOWN by that many cents to be corrected.

stdout (machine readable): one line, two floats:  "<cents> <strength>"
  cents    : offset in [-50, 50)
  strength : peak-to-mean ratio of the deviation histogram (>= 1; ~1 means no
             consistent detune was found, higher means a clear one)
Everything human-readable goes to stderr.
"""

import argparse
import sys
import warnings

import numpy as np
from scipy.io import wavfile

warnings.filterwarnings("ignore")


def main() -> int:
    ap = argparse.ArgumentParser(description="Estimate global tuning offset in cents.")
    ap.add_argument("wav", help="input WAV file (mono or stereo PCM)")
    ap.add_argument("--fmin", type=float, default=55.0, help="lowest frequency analysed (Hz)")
    ap.add_argument("--fmax", type=float, default=4200.0, help="highest frequency analysed (Hz)")
    ap.add_argument("--frame", type=int, default=16384, help="FFT size in samples (more = finer pitch)")
    args = ap.parse_args()

    try:
        sr, x = wavfile.read(args.wav)
    except Exception as e:  # unreadable / not a wav
        print(f"estimate_tuning: cannot read {args.wav}: {e}", file=sys.stderr)
        return 2

    x = np.asarray(x)
    if x.ndim > 1:                      # stereo (or more) -> mono
        x = x.mean(axis=1)
    x = x.astype(np.float64)
    peak = np.max(np.abs(x)) if x.size else 0.0
    if peak > 0:                        # normalise int PCM (or anything) to ~[-1, 1]
        x = x / peak

    N = int(args.frame)
    if x.size < N or peak <= 0:
        print("0.0 1.0")
        print("estimate_tuning: too short or silent; assuming 0 cents", file=sys.stderr)
        return 0

    win = np.hanning(N)
    hop = N // 2                        # 50% overlap: more frames, steadier estimate
    nfreq = N // 2 + 1
    kmin = max(1, int(np.floor(args.fmin * N / sr)))
    kmax = min(nfreq - 2, int(np.ceil(args.fmax * N / sr)))
    mids = np.arange(kmin, kmax + 1)

    NB = 200                            # histogram bins over 100 cents -> 0.5 c each
    hist = np.zeros(NB, dtype=np.float64)

    nframes = 1 + (x.size - N) // hop
    for fi in range(nframes):
        s = fi * hop
        spec = np.abs(np.fft.rfft(x[s:s + N] * win))
        seg_max = spec[mids].max()
        if seg_max <= 0:
            continue
        thresh = seg_max * 0.1
        here, left, right = spec[mids], spec[mids - 1], spec[mids + 1]
        ispk = (here > left) & (here >= right) & (here > thresh)
        if not np.any(ispk):
            continue
        pk = mids[ispk]
        a, b, c = spec[pk - 1], spec[pk], spec[pk + 1]
        la = 20.0 * np.log10(a + 1e-12)
        lb = 20.0 * np.log10(b + 1e-12)
        lc = 20.0 * np.log10(c + 1e-12)
        denom = la - 2.0 * lb + lc
        with np.errstate(divide="ignore", invalid="ignore"):
            delta = np.where(denom != 0.0, 0.5 * (la - lc) / denom, 0.0)
        delta = np.where(np.abs(delta) > 1.0, 0.0, delta)   # guard bad parabolas
        freq = (pk + delta) * sr / N
        good = freq > 0
        freq, mag = freq[good], b[good]
        midi = 69.0 + 12.0 * np.log2(freq / 440.0)
        cents = (midi - np.round(midi)) * 100.0             # [-50, 50)
        idx = np.mod(np.floor((cents + 50.0) / 100.0 * NB).astype(int), NB)
        np.add.at(hist, idx, mag)                           # weight by magnitude

    if hist.sum() <= 0:
        print("0.0 1.0")
        print("estimate_tuning: no usable spectral peaks; assuming 0 cents", file=sys.stderr)
        return 0

    # smooth circularly (the axis wraps at +/-50 cents) then take the mode
    k = 5
    kern = np.hanning(2 * k + 1)
    kern /= kern.sum()
    padded = np.concatenate([hist[-k:], hist, hist[:k]])
    sm = np.convolve(padded, kern, mode="same")[k:-k]

    pk_idx = int(np.argmax(sm))
    w = 4                                                   # sub-bin centroid near the mode
    rel = np.arange(-w, w + 1)
    wsum = sm[(pk_idx + rel) % NB]
    centroid = pk_idx + np.sum(rel * wsum) / np.sum(wsum)
    cents = (centroid + 0.5) / NB * 100.0 - 50.0
    cents = ((cents + 50.0) % 100.0) - 50.0                 # wrap into [-50, 50)
    strength = float(sm.max() / sm.mean())

    print(f"{cents:.2f} {strength:.3f}")
    print(
        f"estimate_tuning: {cents:+.1f} cents (strength {strength:.2f}, "
        f"{nframes} frames @ {sr} Hz)",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
