# Decoder tuning

**Written:** 2026-12-18 14:53 MST
**Last updated:** 2026-12-19 10:55 MST — a steady tone at the lowest energy index keeps its level

This file records changes to our decoder that were chosen by measurement:
what was measured, what was changed, and what the change did. Each section
is one task.

The reference throughout is the Homebrew `codec2` 1.3.0 program `c2dec`,
run as a separate process by `tools/`. No Codec 2 source code was read.
Tasks 3 and 4 used none of David Rowe's writing: every statement there
about the reference comes from running `c2dec` and measuring its output.
Task 5 names the one use of his writing where it comes up.

## Garbage frames and mixed voicing (phase 2, Task 3)

### The problem

A frame of random bits is what a radio decoder hands over after a burst of
bit errors. `tests/common/garbage.rs` makes 20,000 of them (400 seconds).
`c2dec 3200` plays them at an RMS of 4,809 sample units and clips no
samples. Our decoder played them at 24,972 RMS, with 51.7% of all samples
stuck at the `i16` limits: a solid wall of clipped noise, 14 dB louder than
the reference.

Three related cases were tested for the first time in this task:

| Test | What it decodes | Bound |
|---|---|---|
| `garbage_output_is_bounded` | the 20,000 garbage frames | RMS ≤ 4,809 × 10^(3/20) = 6,793; clipped share ≤ 1% |
| `scattered_bit_errors_stay_bounded` | each held-out clip with every 10th frame replaced by a garbage frame | RMS ≤ clean decode + 3 dB; clipped ≤ 1% |
| `quiet_garbage_stays_quiet` | the garbage frames with the energy field forced to index 0 | RMS ≤ 2 × the energy-0 sweep base frame's RMS |

Before any change, all three failed (held-out clip `LJ007-0169.8k` went
from 1,775 RMS clean to 7,397 RMS with scattered errors; quiet garbage came
out at 4,056 RMS against a bound of 18.4). The mixed-voicing test
(`mixed_voicing_decodes_like_unvoiced`) already passed before the change;
see [Mixed voicing](#mixed-voicing) below.

### How the measurements were taken

A throwaway probe in `tools/` (an example program, not committed) decoded
frames with our decoder and with `c2dec`, using the shared sweep frames
(`tests/common/sweep_frames.rs`) and the garbage frames. For each frame the
probe rebuilt the LPC filter `A(z)` from the decoded line spectral
frequencies (LSPs) and evaluated `|1/A(e^{jω})|`, the spectral envelope's
gain, on 2,047 frequencies between 0 and π. "Peak" is the largest value;
"RMS gain" is the root mean square over those frequencies. Both are in dB.

### What the garbage frames do to the envelope

**The LSPs run off the top of the band.** Each of the ten spectrum fields
is a step up from the previous LSP, between 25 and 800 Hz (or 1,400 Hz for
fields 3 to 5). Random steps add up to about 4,000 Hz on average, which is
the top of the band (π). On 80.3% of the garbage frames the sum ran past
π − `MIN_LSP_SEP`.

`stabilize_lsps` then pushed every LSP that overflowed down against π, each
`MIN_LSP_SEP` (0.01 rad, 12.7 Hz) below the next. Two LSPs that close put a
pole of `1/A` almost on the unit circle, so the envelope gets a towering
peak near 4 kHz. On 68.1% of garbage frames some pair of LSPs sat at exactly
`MIN_LSP_SEP`. Real speech never does this: on the 3,265 `c2enc` frames of
the tune clips, no pair was closer than 25 Hz.

**The peak is limited only by a floor.** `lpc_response` divides by
`max(|A|, 1e-4)`, so the gain can never pass 80 dB. On 71% of garbage
frames it hit that limit:

| Envelope on… | p10 | p50 | p90 | p99 | max |
|---|---:|---:|---:|---:|---:|
| garbage, peak, our `lpc_response` (with the floor) | 36.9 | 80.0 | 80.0 | 80.0 | 80.0 |
| garbage, peak, without the floor (f64) | 36.9 | 113.9 | 138.8 | 168.2 | 219.9 |
| garbage, RMS gain | 17.2 | 92.3 | 114.3 | 137.9 | 187.0 |
| tune speech (`c2enc`), peak | 15.9 | 30.0 | 47.4 | 59.7 | 66.8 |
| tune speech (`c2enc`), RMS gain | 5.5 | 16.2 | 31.0 | 40.7 | 46.1 |

So on garbage the floor sets the level, and it sets it 30 to 50 dB above
anything real speech produces.

### How `c2dec` behaves when LSPs crowd together

**Two LSPs pushed together inside the band.** Starting from the sweep's base
frame (energy 16, pitch 64), field `k` was set to index `i` and field `k+1`
to `22 − i`. That slides LSP `k` from 25 Hz above its lower neighbour to 25
Hz below its upper one while every other LSP stays put. Output RMS (steady
tail, post filter off; the post filter gave the same numbers):

| Field 1, gap to lower neighbour | 25 Hz | 50 Hz | 100 Hz | 300 Hz | 500 Hz | 550 Hz (25 Hz to upper) |
|---|---:|---:|---:|---:|---:|---:|
| envelope peak (dB) | 38.9 | 32.5 | 25.8 | 13.7 | 22.2 | 34.4 |
| `c2dec`, voiced | 1,323 | 958 | 680 | 430 | 526 | 948 |
| ours (before), voiced | 493 | 483 | 460 | 374 | 475 | 1,482 |
| `c2dec`, unvoiced | 1,118 | 809 | 568 | 358 | 432 | 785 |
| ours (before), unvoiced | 1,276 | 731 | 497 | 325 | 376 | 697 |

The reference does get louder as a pair closes up: about 10 dB for a 25 dB
rise in the envelope peak. It does not hold the gain flat, and nothing at
the 25 Hz end looks like a hard spacing floor (each 25 Hz step still changes
its level). Field 7 behaved the same way, more mildly (540 at 25 Hz against
430 at 300 Hz).

**LSPs carried past π.** Fields 6 to 9 were all set to index `j`, which
pushes the top LSP's running sum from 3,000 Hz (`j` = 11) to 5,000 Hz
(`j` = 31):

| `j` | raw top LSP (Hz) | envelope peak after our clamping (dB) | `c2dec` unvoiced | ours (before) unvoiced | `c2dec` voiced, pitch 0 | ours (before) voiced, pitch 0 |
|---:|---:|---:|---:|---:|---:|---:|
| 11 | 3,000 | 13.7 | 358 | 325 | 439 | 379 |
| 19 | 3,800 | 10.7 | 239 | 216 | 294 | 253 |
| 21 | 4,000 | 41.8 | 193 | 5,434 | 241 | 8,496 |
| 25 | 4,400 | 54.1 | 217 | 7,956 | 267 | 12,429 |
| 31 | 5,000 | 79.1 | 210 | 17,534 | 258 | 27,351 |

This is the clearest result. The moment the sum passes 4,000 Hz, our
decoder jumps by 28 dB, because its clamped LSPs pile up at π and the
harmonics near 4 kHz land on the resulting peak. `c2dec` does not get louder
at all: its level drifts down a little. Whatever the reference does with an
LSP past π, it does not stack it against π.

(At pitch 64 our voiced output stayed near `c2dec`'s, 233 to 297, because
its harmonics stop at 3,937 Hz and miss the peak. At pitch 0 our decoder
also put an 80th harmonic exactly at π, right on top of it.)

**The energy field still counts.** On the `j` = 31 frame, unvoiced, `c2dec`
rose about 6 dB per 4 energy indices (11 RMS at index 0, 1,817 at index 28),
just as on the base frame. Ours was saturated from index 20 up.

### What was changed

Three changes, each tested against the tune clips and the garbage frames.

**1. Fold LSPs that run past π back into the band** (`src/quant.rs`,
`fold_into_band`). An LSP at frequency ω enters the filter only as the
factor `1 − 2 cos ω z⁻¹ + z⁻²`, and `cos(2π − ω) = cos ω`. So an LSP whose
running sum reaches `ω > π` is decoded as `2π − ω` (sorted and stabilised
as before). This keeps the factor the sum describes instead of piling
every overflowing LSP against π. The probe's re-measured LSPs of `c2dec`'s
output on the overflow frames are consistent with this (for `j` = 23 and
25 the reference's top LSPs measured near 3,650 and 3,800 Hz, where folding
puts them), though that measurement is known to be distorted (see
`field-sweeps.md`, Spectrum), so it is not proof.

After folding, only 9.8% of garbage frames still have a pair at
`MIN_LSP_SEP` (from 68.1%), 5.8% reach the 80 dB floor (from 71%), and the
envelope peak's median drops from 80 to 45 dB. With folding (and changes
2, 4 and 5 below) but no level ceiling, the garbage RMS is 10,059 with
6.1% of samples clipped: much better than 24,972 and 51.7%, but still over
the bound.

No real speech frame overflows, so folding changes nothing on the tune
clips.

**2. Keep the harmonics strictly below π** (`src/synth.rs`). The harmonic
count was `floor(π / Wo)`, which at the longest period (160 samples) gave
80, the last exactly at 4 kHz. It is now `ceil(π / Wo) − 1`, which gives 79
there, the same count the reference's pitch sweep measured (see
`tests/common/sweep_frames.rs`). In a trial with the other changes in
place (before change 4 was added), scattered errors on the tune clips came
out up to 2.89 dB over clean without it (`p297_028_mic2`) and at most 1.94
dB with it; garbage RMS was 5,198 without it and 4,711 with it.

**3. A ceiling on each subframe's level** (`src/synth.rs`, `limit_gain`).
The level of a subframe is its decoded energy (the excitation RMS) times
the envelope's RMS gain over the harmonics actually synthesised. If the
level is over a ceiling, the harmonic amplitudes are scaled down together,
so the shape is kept and only the loudness changes.

- *Above the floor energy* (energy index 1 and up), the ceiling is
  `OUTPUT_CEILING_DB` = 53 dB on the internal scale.
- *At the floor energy* (index 0), the energy field says only that the
  energy is at or below the floor, not how far below. Our own encoder gives
  index 0 to a loud steady tone whose LPC residual is almost nothing (the
  unit test `voiced_vowel_like_tone_preserves_pitch_voicing_and_energy`).
  So a floor subframe may be as loud as the last subframe above the floor,
  and otherwise its envelope gain is held to `FLOOR_GAIN_CEILING_DB` = 14
  dB. The borrowed level dies away by `HOLD_DECAY_DB` = 0.5 dB per floor
  subframe (see [The hold's decay](#the-holds-decay) below). A stream that
  starts with, or consists of, random index-0 frames stays quiet; a tone
  that started loud keeps most of its level for a few hundred
  milliseconds.

The decoder carries the (decaying) last level above the floor from
subframe to subframe (`SynthesizerState::last_level`).

**4. Restart the running phase in floor-energy subframes.** This was not
planned. Change 5 below (mixed voicing) made `decoder_recovers_after_garbage`
fail on clip `2078_142845_000044_000001`: after garbage, LSD 5.29 dB against
a control (the same clip after another clip) of 2.74 dB, limit +2 dB. Both
numbers are mostly about the voiced phase: the decoder's running phase
carries on from whatever it decoded before, so two decoders with different
histories differ by a constant phase offset forever, and LSD reads that as a
spectral gap. Mixed voicing happened to give the control a lucky offset.

Floor-energy subframes are synthesised with random phases, so the running
phase is free to restart there. Setting it to 0 in each floor subframe makes
the next voiced stretch after a silence independent of what came before. On
the recovery test, `2078_142845_000044_000001` now gives 1.857 dB after
garbage against 1.862 dB for the control, and `LJ007-0169` (which has no
floor frames early on) 5.68 against 5.05. A trial that restarted the phase
at every voiced onset instead made both match too, but worsened the tune
clips' mean `oo-env` gap by 0.009; restarting in silence only cost 0.005.

**5. Mixed voicing.** `voicing.tsv` records that on the reference only
`1 1` is periodic; `1 0` and `0 1` decode like `0 0`. Our decoder voiced
each 10 ms half from its own bit. Now both halves are voiced only when both
bits are set.

### How the two ceilings were chosen

**`OUTPUT_CEILING_DB` = 53 dB.** Tried on the tune clips and the garbage
frames:

| Ceiling | Garbage RMS (`c2dec`: 4,809) | Garbage clipped | Scattered errors, worst tune clip | Tune clean decodes |
|---:|---:|---:|---:|---|
| none | 10,059 | 6.1% | +8.17 dB | — |
| 46 dB | 2,632 | 0% | +0.29 dB | up to 0.59 dB quieter (`LJ017-0215`) |
| 50 dB | 3,689 | 0% | +1.05 dB | `LJ017-0215` 0.16 dB quieter, the rest unchanged |
| 53 dB | 4,711 | 0% | +2.04 dB | all unchanged |
| 56 dB | 5,943 | 0.12% | +2.96 dB | all unchanged |

(Every row has the final code otherwise, including the 14 dB floor
ceiling. "Unchanged" means the clean decode's RMS is the same as with no
ceiling, to the sample unit.)

53 dB is the lowest of these ceilings that leaves every tune clip's clean
decode unchanged, so it touches only implausible frames. It also makes our
garbage output about as loud as `c2dec`'s (4,711 against 4,809 RMS,
−0.2 dB), which is the goal for the decoder's sound, while keeping
scattered errors on the tune clips 1 dB inside the +3 dB bound. Loud speech
stays close to the reference: with each tune clip scaled ×4, our encoder
and decoder give 4,634 to 6,050 RMS against `c2dec`'s 5,273 to 6,177 (in
an earlier trial a 50 dB ceiling had cost 1 to 2 dB more there).

**`FLOOR_GAIN_CEILING_DB` = 14 dB.** On the quiet-garbage frames (energy
index 0, which the bound compares with the energy-0 base frame at 9.3 RMS,
envelope gain 8.8 dB):

| Floor ceiling | Quiet-garbage RMS | Bound |
|---:|---:|---:|
| none | 557 | 18.6 |
| 20 dB | 25.9 | 18.6 |
| 16 dB | 18.1 | 18.6 |
| 14 dB | 15.1 | 18.6 |

14 dB leaves 1.8 dB of room under the bound; 16 dB leaves 0.2 dB. The
floor ceiling changes nothing in the scattered-error or garbage results.

`c2dec` itself does not meet this bound: on the same quiet-garbage frames it
gives 323 RMS against 23.8 for its own energy-0 base frame. So this ceiling
makes our decoder quieter than the reference on index-0 frames that follow
no louder frame, which costs a little on the tune clips (below).

### The hold's decay

The first version of the hold never decayed. Review found the consequence:
after any subframe above the floor, the floor ceiling was effectively off
for the rest of the stream, so index-0 garbage after speech could play at
up to the last speech level. `quiet_garbage_stays_quiet` only tests a fresh
decoder, so it missed this.

A new test, `quiet_garbage_settles_after_loud_frames`, decodes a loud
lead-in and then 2,000 index-0 garbage frames, and requires that after
`QUIET_SETTLE_FRAMES` = 50 frames both the next 25 frames and the whole
rest of the run are within the same bound `quiet_garbage_stays_quiet` uses
(2 × the energy-0 base frame's RMS, 18.5). The lead-ins are a held-out
speech clip, 50 copies of the base frame at energy index 31, and 50 raw
garbage frames. Without a decay (RED):

```
after speech: first 35 frames RMS 15.6, next 100 14.8, rest 15.2 (bound 18.5)
after energy-31 base frame: first 35 frames RMS 441.9, next 100 134.0, rest 160.2 (bound 18.5)
```

The decay was chosen against the tone unit tests in `src/lib.rs`, which are
why the hold exists: a loud tone our encoder sends at energy index 0 must
still decode above 1,500 RMS in its last frame (6 frames for the 20 ms
mode, 4 frames for the 40 ms mode).

| `HOLD_DECAY_DB` | 20 ms tone, last frame | 40 ms tone, last frame | after energy-31 lead-in: settled by |
|---:|---:|---:|---|
| 0 (no decay) | 4,859 | 3,778 | never (rest 160 RMS) |
| 0.5 | 3,250 | 2,084 | 30 frames (with a 25-frame window) |
| 0.75 | 2,661 | 1,553 | — |
| 1.0 | 2,180 | 1,160 (fails) | — |

0.5 dB per subframe keeps the 40 ms tone 2.9 dB above its minimum, where
0.75 would leave 0.3 dB. From the highest level a subframe can have (the
53 dB output ceiling) down to the floor ceiling's level (−10 + 14 = 4 dB)
is 49 dB, which 0.5 dB per subframe removes in 98 subframes, 49 frames. So
`QUIET_SETTLE_FRAMES` = 50 is the settling time the decay guarantees, not
just one that happened to pass. Measured with 50 (final):

```
after speech: first 50 frames RMS 15.0, next 25 14.3, rest 15.2 (bound 18.5)
after energy-31 base frame: first 50 frames RMS 351.4, next 25 15.1, rest 15.2 (bound 18.5)
after raw garbage: first 50 frames RMS 154.1, next 25 13.9, rest 15.1 (bound 18.5)
```

On the tune clips the decay costs 0.019 dB of same-bits LSD (6.823 →
6.842); |`dec-level` gap| 0.604 → 0.601, `oo-lsd` gap −0.250 → −0.242,
the envelope gaps unchanged.

### The effect on the tune clips

Means over the 10 tune clips, from `baseline::score_clip` (lower LSD is
better; envelope gaps are ours minus the yardstick's, higher is better):

| | same-bits LSD | `dec-env` gap | \|`dec-level` gap\| | `oo-lsd` gap | `oo-env` gap |
|---|---:|---:|---:|---:|---:|
| before | 6.759 | −0.0124 | 0.606 | −0.277 | −0.0105 |
| mixed voicing only | 6.735 | −0.0133 | 0.561 | −0.249 | −0.0110 |
| + harmonics below π | 6.751 | −0.0132 | 0.562 | −0.254 | −0.0101 |
| + ceilings (with the level hold) | 6.829 | −0.0131 | 0.560 | −0.254 | −0.0104 |
| + phase restart | 6.823 | −0.0126 | 0.604 | −0.250 | −0.0155 |
| + hold decay 0.5 dB (final) | 6.842 | −0.0126 | 0.601 | −0.242 | −0.0155 |

Folding and the 53 dB ceiling change nothing on these clips. The floor
ceiling costs 0.08 dB of same-bits LSD, all of it on index-0 frames at the
start of a clip, before any louder frame (a version without the level hold
cost 0.21 dB). The phase restart moves the level gap back to where it was
and costs 0.005 in `oo-env`. The hold's decay costs another 0.019 dB of
same-bits LSD.

### Results

| Check | Before | After |
|---|---:|---:|
| garbage RMS (limit 6,793) | 24,972 | 4,711 |
| garbage clipped share (limit 1%) | 51.7% | 0.0% |
| quiet garbage RMS (limit 2 × 9.3) | 4,056 | 15.1 |
| quiet garbage after an energy-31 lead-in, after 50 frames (limit 18.5) | — | 15.2 |
| scattered errors, held-out, worst (limit +3 dB) | `LJ007-0169`: 1,775 → 7,397 (+12.4 dB) | `LJ007-0169`: 1,725 → 2,165 (+2.0 dB) |
| scattered errors, clipped share, worst | 5.8% | 0.0% |
| `1 0` periodicity at the base pitch (`c2dec`: 0.369) | 0.345 | −0.021 (same as `0 0`) |
| `0 1` periodicity (`c2dec`: 0.341) | 0.307 | −0.021 |

The held-out clips were only scored, never used to choose.

The `loud-clip` mark (each held-out clip ×4, our clipped share at most
`c2dec`'s + 0.01) passed before this change (worst 0.15%, `c2dec` 0%) and
still passes (worst 0.0%). It stays as a guard rail.

## Envelope correlation (phase 2, Task 4)

### The problem

The envelope marks compare loudness contours. For each 20 ms frame, take
the RMS of the decoded speech and of the original; `envelope_corr` is the
Pearson correlation of those two sequences, after the decoded signal has
been lined up with the original by the scoring's delay search. `dec-env`
(our decoder on `c2enc`'s bits) must reach the yardstick's correlation
(`c2enc` → `c2dec`) minus 0.010 on every held-out clip, and `oo-env` (our
encoder and decoder) the yardstick minus 0.020. Before this task both
failed on three of the five held-out clips, worst on `LJ007-0169`
(`dec-env` 0.041 below the yardstick, `oo-env` 0.040 below). On the tune
clips the mean gaps were −0.0126 and −0.0155.

*These envelope figures predate the 2026-12-20 correction to the delay they are scored at; see the note in [`2026-12-pass-marks-proposal.md`](2026-12-pass-marks-proposal.md).*

### Step 1: delay, delay sweep and onset

A throwaway probe in `tools/` (not committed) scored the ten tune clips.

**Delays.** "Coarse → refined" is the scoring's delay: the loudness-contour
match, then the LSD-minimising lag within ±40 samples. The last column is
our decoder's delay behind `c2dec` on the same bits (signed: negative means
ours leads).

| Clip | `c2enc` → `c2dec` | `c2enc` → ours | ours → ours | ours behind `c2dec` |
|---|---:|---:|---:|---:|
| `2078_142845_000044_000001` | 149 → 158 | 151 → 161 | 147 → 113 | 21 → −1 |
| `251_137823_000031_000001` | 180 → 161 | 171 → 159 | 181 → 163 | 26 → 2 |
| `3000_15664_000010_000001` | 171 → 161 | 154 → 142 | 170 → 185 | 9 → 22 |
| `3853_163249_000098_000000` | 172 → 148 | 164 → 166 | 170 → 191 | −9 → −6 |
| `7976_105575_000005_000000` | 150 → 160 | 152 → 120 | 159 → 119 | 13 → 8 |
| `LJ017-0215` | 167 → 169 | 165 → 154 | 157 → 170 | 10 → −4 |
| `LJ035-0053` | 138 → 164 | 163 → 123 | 177 → 137 | −3 → −4 |
| `LJ042-0139` | 171 → 157 | 158 → 176 | 173 → 133 | 14 → 2 |
| `p297_028_mic2` | 155 → 165 | 168 → 169 | 155 → 117 | −7 → −5 |
| `p316_279_mic2` | 153 → 152 | 149 → 136 | 160 → 199 | −14 → −14 |

The two decoders have the same delay: directly against each other, ours is
within −14 to +22 samples of `c2dec` (mean +0.0). The earlier lead, an
LSD-minimising lag of 104 to 130 samples for ours against about 160 for
`c2dec`, is the refinement step wandering on individual clips (113 to 199
here for ours → ours), not a constant offset in the decoder.

**Envelope correlation at a forced delay.** Mean over the tune clips, with
the decoded signal shifted by each delay instead of the searched one
(every 10 samples from 0 to 320 were measured; a selection):

| Delay | 0 | 80 | 120 | 150 | 160 | 170 | 200 | 240 | 320 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `c2enc` → `c2dec` | 0.868 | 0.943 | 0.964 | 0.972 | **0.973** | 0.972 | 0.963 | 0.943 | 0.863 |
| `c2enc` → ours (before) | 0.852 | 0.930 | 0.951 | 0.961 | **0.962** | 0.962 | 0.953 | 0.931 | 0.855 |
| ours → ours (before) | 0.852 | 0.928 | 0.949 | 0.960 | **0.961** | 0.961 | 0.953 | 0.934 | 0.856 |
| `c2enc` → ours (after) | 0.869 | 0.944 | 0.965 | 0.971 | **0.973** | 0.972 | 0.965 | 0.942 | 0.867 |
| ours → ours (after) | 0.869 | 0.942 | 0.963 | 0.971 | **0.972** | 0.971 | 0.964 | 0.944 | 0.868 |

Before the change our curves peak at the same delay as the yardstick's,
160 samples, and sit about 0.011 below it at every delay. No choice of
delay closes the gap, so it is not a delay.

**Onset.** 25 frames at energy index 0 followed by 25 steady `base_frame`s
(post filter on; off gave the same). "Half" is where a 40-sample sliding
RMS first reaches half the final level, counted from the first steady
frame's input boundary:

| | ours (before) | `c2dec` |
|---|---:|---:|
| voiced onset, half level at | +71 | +97 |
| unvoiced onset, half level at | +76 | +104 |
| voiced offset (steady → index 0), half level at | +58 | +39 |

Ours rises about 26 samples early and falls about 19 late: the reference
rises late and falls early, which is what interpolating the energy in the
log domain (dB) does, against our linear interpolation at α 0.5. A trial
of geometric (log-domain) energy interpolation moved our voiced onset to
+107, close to `c2dec`, but changed the tune-set `dec-env` gap by only
−0.0001 and `oo-env` by +0.0003, and pushed the mean |`dec-level`| gap from
0.601 to 0.698 dB. Interpolation timing is real but is not the envelope
gap, so it was not kept.

**Where the gap is.** Three tune clips carried most of it
(`3853_163249_000098_000000`, `7976_105575_000005_000000`, `LJ017-0215`:
our frame RMS sequence correlated 0.917 to 0.943 with `c2dec`'s). Listing
their frames by the size of the level difference from `c2dec` showed one
pattern: the loudest errors (ours 4 to 7.6 dB louder) were voiced frames
with spectrum field 1 at index 0 or 1, which puts the second LSP 25 Hz
above the first, a very sharp formant, mostly at a high pitch (pitch index
75 to 120).

### Diagnosis: the harmonic amplitudes

(These steady-frame measurements can be re-run with the committed
`harmonic-compare` tool; see [Re-running the harmonic
measurements](#re-running-the-harmonic-measurements).)

A sweep isolated it. Steady voiced frames with spectrum `[10, f, 10, 8,
20, 12, 9, 10, 12, 8]` at energy 16, with the pitch index swept from 40 to
126 (post filter off):

| | `c2dec` RMS | ours (before) RMS |
|---|---|---|
| `f` = 0 (sharp formant) | 2,270 to 2,328 at every pitch | 650 to 5,501: −11.0 dB to +7.5 dB from `c2dec` |
| `f` = 8 (ordinary spacing) | flat | −1.0 to −2.0 dB from `c2dec` |

The reference's loudness does not depend on where the harmonics fall
against a sharp peak; ours swung by 18 dB. Our decoder took each harmonic's
amplitude as the envelope `|1/A|` at the harmonic's frequency, so a
harmonic landing on a sharp peak got the peak's full height and one between
peaks got almost nothing. Its loudness tracked the alignment of the
harmonics with the peak, which `c2dec`'s does not. This is the envelope
gap: real speech frames with a sharp formant came out several dB too loud
or too quiet, frame by frame, which the RMS contour reads directly.

### What was changed

**1. Harmonic amplitudes from band power** (`src/synth.rs`,
`band_powers`). Each harmonic `m` now takes the envelope's power
`|1/A(e^{jω})|²` averaged over its band, `(m − ½)·Wo ≤ ω < (m + ½)·Wo`,
evaluated on the 2,048-point grid (3.9 Hz apart) by one FFT of `A` per
subframe. The phase is still the envelope's minimum phase at the harmonic.
Re-running the pitch sweep: ours is now within −1.5 to −2.0 dB of `c2dec`
at every pitch, for `f` = 0 and `f` = 8 alike. The width of the band was
tried at ±0.25·Wo and ±0.35·Wo as well as ±0.5·Wo; the full band gave the
best tune-set envelope and level figures together (table below), and it is
the band a harmonic actually stands for.

Band power alone closes the envelope gap on the tune clips but costs
loudness: the mean |`dec-level`| gap went from 0.601 to 0.900 dB, worst
`LJ017-0215` at −1.47 dB, which is over the 1.00 dB limit on the tune set
itself. That tune-set failure is what justified the shaping below. (The
held-out marks were also run at this point, as a check, and showed the
same failure: `LJ007-0169` at −1.46 dB. That figure did not choose
anything; the two changes below and their values come from the steady
frames and the tune clips.) A frame-by-frame breakdown showed two
separate causes, both visible on steady frames, harmonic by harmonic (a
Hann-windowed DFT at each harmonic's frequency over 3,200 samples of a
steady stretch):

**2. The first harmonic below 150 Hz** (`H1_EDGE`, `H1_GAIN`). With the
`base_frame` spectrum, at every pitch where the first harmonic is below
150 Hz, `c2dec`'s first harmonic is about 29 dB below where its neighbours
put it (ours − `c2dec`: +26.7 to +28.1 dB on the first harmonic against
−1.4 to −2.0 dB on the second), measured at 50, 64, 77, 105, 132, 137, 143,
146 and 148 Hz. At 151, 154, 159 and 225 Hz the first harmonic is not
touched. It is the first harmonic, not a high-pass: at a 50 Hz pitch the
second harmonic, at 100 Hz, is not reduced. The same holds on a second
spectrum (`[5, 15, 15, 12, 12, 12, 9, 9, 9, 9]`: first harmonic +26.4 dB,
second −1.6 dB, at 105 Hz). Unvoiced frames show it too: below 125 Hz,
where our unvoiced synthesis puts its first two 50 Hz components, ours had
5.3 to 6.7 dB more power than `c2dec`. Our decoder now multiplies a first
harmonic below 150 Hz by `H1_GAIN` = 0.0355 (−29 dB), voiced or unvoiced.

On real speech this matters in quiet frames: frames with a very low first
LSP (spectrum field 0 at index 0 to 2) and a low pitch had a strong first
harmonic in ours and almost none in `c2dec`, so ours played them 4 to 9 dB
louder. That is what made `3000_15664_000010_000001`,
`251_137823_000031_000001` and `p316_279_mic2` come out louder than the
others.

**3. The step at 1 kHz** (`BASS_EDGE`, `BASS_GAIN`). Below 1 kHz,
`c2dec`'s harmonics are louder, relative to ours, than above it. The mean
difference (ours − `c2dec`, dB) of the harmonics from 150 Hz to 1 kHz
against those from 1 to 3 kHz, after change 1:

| Spectrum | pitch index 20 | 40 | 64 | 90 | 115 |
|---|---:|---:|---:|---:|---:|
| `[11, 11, 11, 9, 9, 9, 11, 11, 11, 11]` (`base_frame`) | 1.96 | 1.73 | 1.86 | 1.81 | 1.45 |
| `[5, 15, 15, 12, 12, 12, 9, 9, 9, 9]` | 1.85 | 1.99 | 1.95 | 1.98 | 1.68 |
| `[8, 8, 14, 10, 10, 10, 12, 12, 10, 10]` | 2.42 | 2.36 | 2.37 | 2.36 | 2.33 |

The step falls between 942 and 1,047 Hz (at a 105 Hz pitch) and between
900 and 1,125 Hz (at 225 Hz), so it was placed at 1 kHz. Unvoiced frames
show it too (the 0 to 1 kHz bands of a Welch spectrum averaged 1.4 dB
below `c2dec`, the 1 to 2 kHz bands 0.9 dB above). Our decoder now
multiplies every harmonic below 1 kHz by `BASS_GAIN` = 1.24 (1.87 dB, the
typical step above), voiced or unvoiced. The value is the measured step;
it was not tuned.

These two are among the leads phase 2's Task 5 is to measure (the 1 kHz
step and the first harmonic about 26.8 dB down). They are taken here
because without them the band-power change fails the `dec-level` mark on
the tune set (worst 1.47 dB on `LJ017-0215`); Task 5 starts from them.

`SYNTH_GAIN` was left at 1.135. With all three changes a steady voiced
`base_frame` decodes within +0.1 dB of `c2dec` at every energy index from 3
to 30, and an unvoiced one +0.7 to +0.8 dB (with band power alone they
were −1.2 dB and −0.3 to −0.4 dB). Raising the overall gain instead of the shelf (×1.342 to
match the level) did as well on the level marks but cost 0.6 dB of
same-bits LSD, so the shelf was kept.

### The effect on the tune clips

Means over the 10 tune clips (envelope and LSD gaps are ours minus the
yardstick; worst clip in brackets):

| | `dec-env` gap | `oo-env` gap | \|`dec-level`\| gap | `dec-lsd` gap | `oo-lsd` gap | same-bits LSD |
|---|---:|---:|---:|---:|---:|---:|
| before | −0.0126 (−0.0442) | −0.0155 (−0.0444) | 0.601 (1.12) | −0.340 | −0.242 | 6.842 |
| band power (±0.5·Wo) only | +0.0018 (−0.0054) | −0.0005 (−0.0125) | 0.900 (1.47) | −0.317 | −0.221 | 6.875 |
| band power ±0.25·Wo only | +0.0004 (−0.0140) | −0.0025 (−0.0113) | 0.768 (1.30) | −0.343 | −0.240 | 6.840 |
| band power ±0.35·Wo only | +0.0017 (−0.0087) | −0.0006 (−0.0075) | 0.841 (1.37) | −0.332 | −0.232 | 6.854 |
| band power + first harmonic | −0.0009 (−0.0062) | −0.0034 (−0.0121) | 1.484 (1.80) | −0.323 | −0.229 | 6.748 |
| band power + 1 kHz step | +0.0011 (−0.0064) | −0.0007 (−0.0133) | 1.049 (2.40) | −0.121 | −0.020 | 6.944 |
| band power + both (final) | −0.0015 (−0.0065) | −0.0036 (−0.0129) | 0.192 (0.48) | −0.144 | −0.055 | 6.824 |

With both low-frequency changes, the spread of the per-clip level gaps
fell from 1.66 dB (+0.54 to −1.12) to 0.68 dB (+0.48 to −0.20). The cost is
in LSD against the original: about 0.2 dB on both paths, still well inside
the yardstick (the marks allow +0.4 and +0.5 dB above it). On the tune set
every mark but `same-bits` passes (`pass-marks -- .. --set tune`).

`OUTPUT_CEILING_DB` still touches no tune-clip frame: raising it to 90 dB
changes none of the figures above.

### Results on the held-out clips

The held-out clips chose nothing: the changes and their values were picked
on the steady frames and the tune clips. The held-out marks were run once
mid-way, with band power alone, as a check (see above); the table below is
the run after the changes were final.

| Clip | `dec-env` gap before | after | `oo-env` gap before | after |
|---|---:|---:|---:|---:|
| `LJ007-0169` | −0.0409 | −0.0003 | −0.0399 | +0.0005 |
| `LJ008-0071` | −0.0264 | +0.0103 | −0.0366 | +0.0055 |
| `p271_397_mic2` | −0.0041 | +0.0015 | −0.0060 | +0.0017 |
| `p308_340_mic2` | −0.0090 | +0.0085 | −0.0056 | +0.0121 |
| `p317_197_mic2` | −0.0409 | −0.0059 | −0.0387 | −0.0071 |
| limit | −0.010 | | −0.020 | |

Other figures that moved:

| Check | Before | After |
|---|---:|---:|
| held-out \|`dec-level`\| gap, worst (limit 1.00 dB) | 0.90 (`LJ007-0169`) | 0.55 (`p317_197_mic2`) |
| held-out `oo-lsd`, `p271_397_mic2` (limit 8.66 dB) | 8.19 | 8.22 |
| held-out same-bits LSD, mean (ignored until Task 5; limit 5.82) | 6.62 | 6.67 |
| garbage RMS (`c2dec`: 4,809; limit 6,793) | 4,711 | 4,819 |
| scattered errors, worst (limit +3 dB) | +2.0 dB (`LJ007-0169`) | +2.5 dB (`LJ007-0169`, 1,509 → 2,007) |
| quiet garbage RMS (bound 2 × energy-0 base frame) | 15.1 (bound 18.6) | 15.2 (bound 21.2) |
| decode speed, release | 187× real time | 47× real time |

The decode speed fell because of the FFT per subframe; it stays well above
the 10× floor.

### Voicing changes

`tests/decoder_timing.rs`, `voicing_change_has_no_click` (Review Focus 4),
decodes 20 voiced `base_frame`s, 20 unvoiced and 20 voiced, and requires
the largest sample-to-sample step within ±80 samples of each change to be
at most twice the largest inside the steady voiced run. It passed before
the change (steps 1,032 and 853 against a steady 1,055) and passes after
it (1,084 and 904 against 1,107); it stays as a guard rail.

### Constants

| Constant | Value | What it does | How it was reached |
|---|---|---|---|
| band width in `band_powers` | ±0.5·Wo | each harmonic's band for the envelope power | measured: `c2dec`'s loudness is flat against pitch; ±0.25 and ±0.35 tried on the tune clips |
| `H1_EDGE` | 150 Hz | first harmonics below it are reduced | measured: reduced at 148 Hz, not at 151 Hz |
| `H1_GAIN` | 0.0355 (−29 dB) | amplitude gain on such a first harmonic | measured: +27.4 dB (ours − `c2dec`) on the first harmonic against −1.8 dB on its neighbours |
| `BASS_EDGE` | 1 kHz | harmonics below it are raised | measured: the step lies between 942 and 1,047 Hz |
| `BASS_GAIN` | 1.24 (+1.87 dB) | amplitude gain below `BASS_EDGE` | measured: the step is 1.45 to 2.42 dB, typically 1.9 |

## Shaping the spectrum like the reference (phase 2, Task 5)

### The problem

The `same-bits` mark decodes `c2enc`'s bits with our decoder and with
`c2dec`, and scores the two outputs against each other with the
log-spectral distance (LSD): for each 20 ms frame, the RMS difference in dB
between the two log power spectra (Hann window, 256-point DFT, 300 to
3,400 Hz), averaged over frames. The mark is the mean over clips, and must
be at most F + 1.0, where F is what `c2dec` scores against itself when its
start-up state is changed by one repeated frame (4.833 dB on the tune clips,
4.819 on the held-out ones). Before this task our decoder was at 6.824 dB on
the tune clips (limit 5.833) and 6.67 on the held-out ones (limit 5.82).

### Where the distance came from

A throwaway probe (`tools/examples/`, not committed) lined our decode up
with `c2dec`'s on each tune clip and averaged, bin by bin, our log power
minus `c2dec`'s. On voiced frames ours came out **+2.6 to +4.4 dB** higher
from 1 to 3.3 kHz, and on unvoiced frames +1.1 to +4.2 dB, while the two
outputs' RMS levels agreed (mean level gap 0.0 to 0.5 dB). Equal power but
a higher mean log power means `c2dec`'s spectra have deeper valleys.
Grouping the bins by how far the frame's LPC envelope (from the bits) sits
below its own mean power showed it plainly: on voiced frames above 1 kHz,
ours was +2.0 dB at the envelope's mean, +3.8 dB 20 dB below it and
+4.4 dB 35 dB below it; only bins 10 dB above the mean agreed (+0.4 dB).

A dump of individual frames said the same: where `c2dec` has a formant
peak our spectrum matches it within 1 dB, and between formants ours is 4 to
8 dB louder.

### Step 1: the leads, measured on steady frames

(The probe behind this step was not committed, but its steady-frame
measurements now are: see [Re-running the harmonic
measurements](#re-running-the-harmonic-measurements).)

All of these use the shared sweep frames (`tests/common/sweep_frames.rs`):
50 copies of one frame, the last 25 frames (4,000 samples) measured with a
Hann-windowed DFT at each harmonic's frequency. "d" below is `c2dec` minus
ours, in dB, harmonic by harmonic.

**`--nopf` changes nothing at 3200 bit/s.** On all ten tune clips' bits,
`c2dec --nopf` gave output identical to the default (LSD 0.000 on every
clip), as Task 2 found on steady frames. So whatever `c2dec` does to the
spectrum, the `--nopf` flag does not switch it off in this mode.

**Quiet harmonics are pushed further down (the post-filter lead).** 90
spectrum rows (each field at indices 0, 3, 6, 9, 14, 19, 24, 28 and 31 in
the base frame), voiced, grouped by how far our harmonic sits below the
row's mean harmonic power, above 1 kHz:

| Our harmonic vs the row's mean | pitch 20, energy 24 | pitch 64, energy 24 | pitch 110, energy 24 | pitch 20, energy 8 |
|---|---:|---:|---:|---:|
| 0 to +5 dB | +0.1 | +0.0 | +0.5 | +0.1 |
| −5 to 0 dB | −0.2 | −0.3 | −0.1 | −0.2 |
| −15 to −10 dB | −0.8 | −0.8 | −0.6 | −0.9 |
| −25 to −20 dB | −1.8 | −1.6 | −1.5 | −3.7 |
| −35 to −30 dB | −2.8 | −2.6 | −2.4 | −5.0 |
| −45 to −40 dB | −6.4 | −4.5 | −4.6 | — |

It depends on the harmonic's level relative to the rest of the frame, not
on pitch. Energy does not move it down to about −15 dB (energy 16 gives the
same figures as energy 24); at energy 8 the deeper groups read lower,
because there many of those harmonics are near the absolute floor of the
next lead, and only the ones above it are counted. This is what an
LPC post filter does. David Rowe's blog post "LPC Post Filter for Codec 2"
(rowetel.com, `?p=2661`) is described in search results as a filter built
from the LPC information, using no extra bits, that strengthens spectral
peaks and attenuates valleys, with a lift of about 3 dB below about 1 kHz
because the filtered speech sounded thin. That page itself is no longer
online (the blog is retired and archived), so only that summary was used,
and no parameter values came from it. That is the only use of Rowe's
writing in this task.

The form used is the textbook pole-zero LPC post filter of Chen and Gersho
("Adaptive postfiltering for quality enhancement of coded speech", IEEE
Trans. Speech and Audio Processing, 1995): each harmonic's amplitude is
multiplied by `|A(e^{jω}/β)| / |A(e^{jω}/γ)|` and the harmonics are then
rescaled to keep their total power. Fitted to all the steady rows at
pitch 20 (2,836 harmonics, one free level per row and a free step below
1 kHz), the RMS of d fell from 1.02 dB with no filter to 0.67 dB at
`γ` = 0.95, `β` = 0.90 (0.57 dB once the band sums below were in). A plain
power law on the envelope (`|1/A|^α`) did worse (0.85 dB at best), and so did
a knee on relative level (0.86 dB). The fit is shallow along `γ − β` ≈ 0.05
to 0.1. The first pass of Step 2 then chose 0.93/0.87 on the tune clips;
that choice went with the dropped floor change, and the committed values
are this fit's 0.95/0.90 (see Step 2).

**Weak harmonics "removed".** Task 2 saw `c2dec`'s weakest harmonics at the
DFT's floor. Counting a harmonic as removed when `c2dec`'s amplitude is
under 1 sample unit, the removed share in a relative-level group grows as
the energy falls (at −30 to −25 dB: 0% at energy 24, 55% at energy 16, 88%
at energy 8), so it is an absolute level, about 1 sample unit, and not a
level relative to the frame. On speech this did not carry over: zeroing our
harmonics below an absolute amplitude made `same-bits` worse at every
threshold tried (from 5.960 dB: 6.276 at 0.5 sample units, 6.716 at 1, 7.632
at 2, 9.200 at 4). It was not kept; the post filter covers the relative
part.

**+1.3 to 1.5 dB at multiples of 250 Hz.** At a 50 Hz pitch (index 0), a
peak search ±12 Hz around each harmonic put every `c2dec` harmonic at its
exact frequency, so it is not a frequency error. The louder harmonics are
the ones whose bands, on a 512-point grid (15.625 Hz apart), take 4 grid
points instead of 3: with `Wo` = 3.2 points, a band from `round((m − ½)·Wo)`
to `round((m + ½)·Wo)` takes 4 points exactly when `m` is a multiple of 5,
and 10·log₁₀(4/3) = 1.25 dB. So `c2dec`'s amplitudes behave like a band
*sum* of the envelope's power on a 512-point grid. With our band power
computed that way (sum over the band's grid points, divided by the band's
nominal width `Wo` so the overall level is unchanged), our harmonics 5 and
10 came out at 43.72 and 43.01 dB against `c2dec`'s 43.80 and 43.14 (42.76
and 42.02 before), and their neighbours stayed within 0.2 dB.

**The step at 1 kHz** (Task 4's `BASS_GAIN`, 1.87 dB). With every change
of the first pass in place (Step 2, including the floor change that was
later dropped), the free step below 1 kHz in the steady-row fit
came out at −0.21 dB (pitch 20) and −0.25 dB (pitch 64): the reference's
step measures about 1.64 dB against our current amplitudes. On the tune
clips 1.64 dB lowered `same-bits` by only 0.004 dB (5.812 → 5.808) and
moved the worst tune `dec-env` gap from −0.0064 to −0.0090 (limit
−0.010), so `BASS_GAIN` was left at 1.24. (0 dB: 5.827 and a 1.85 dB
level gap; 2.2 dB: 5.835.)

**The first harmonic about 27 dB down** (Task 4's `H1_GAIN`). With the
first pass's other changes in place, removing the cut raised `same-bits` from 5.812 to
5.914 dB and the worst |`dec-level`| gap from 0.46 to 2.56 dB, so it stays.

Two more leads turned up in the speech breakdown, by voicing and by energy
index:

**Unvoiced frames are a little quieter in `c2dec`.** Steady unvoiced base
frames: `c2dec` 28.4, 40.9 and 358 RMS at energy 2, 4 and 16 against our
30.8, 44.2 and 383, that is −0.7 dB, −0.7 dB and −0.6 dB. `c2dec`'s
unvoiced output does not depend on the pitch field: the spread of its
160-sample log spectra was the same at pitch index 0, 20, 64 and 110
(12.3 to 12.7 dB), as ours with its fixed 50 Hz spacing (12.3). So our
unvoiced subframes above the floor energy are now 0.7 dB quieter
(`UNVOICED_GAIN` = 0.923); the spacing was left alone.

**Floor-energy frames are voiced in `c2dec`.** On the tune clips 333 voiced
frames at energy index 0 scored a frame LSD of 8.0 dB against about 5 for
voiced speech, and ours were 3.0 dB quieter than `c2dec`. A steady voiced
base frame at energy index 0: `c2dec` 23.8 RMS with periodicity 0.95 at the
base period (as at every other energy index), ours 10.6 RMS with
periodicity −0.01, because Task 3 synthesises floor subframes as noise at
half amplitude. This lead was tried (floor subframes voiced when the bits
say so, the running phase restarting only in unvoiced ones, and the scale
0.5 raised to 0.6 on the tune clips) and then **dropped**; see Step 2.

Our level hold (Task 3) was kept throughout; without it the tune clips did
worse (`same-bits` 5.900 at scale 0.6, worst |`dec-level`| 1.12 dB). Scale
1.0, which matches `c2dec` on the steady frame (24.7 RMS), was too loud on
speech with the hold in place (worst |`dec-level`| 1.03 dB). The scale scan
(floor voiced, post filter 0.95/0.90, with the band sums and unvoiced gain):

| Floor scale | 0.4 | 0.5 | 0.6 | 0.7 |
|---|---:|---:|---:|---:|
| tune `same-bits` (dB) | 5.887 | 5.863 | 5.856 | 5.867 |
| worst tune `dec-env` gap | −0.0100 | −0.0097 | −0.0064 | −0.0064 |

### Step 2: the leads one at a time on the tune clips

"Worst" columns are the tune clips' worst gaps against the yardstick
(`c2enc` → `c2dec`); marks: `dec-lsd` ≤ +0.4, `oo-lsd` ≤ +0.5,
|`dec-level`| ≤ 1.0, `dec-env` ≥ −0.010, `oo-env` ≥ −0.020.

**First pass, with the floor change.** Each row adds one lead to the row
above; the post filter here is at 0.93/0.87 (chosen on the tune clips, see
below).

| | same-bits | worst `dec-lsd` | worst `oo-lsd` | worst \|`dec-level`\| | worst `dec-env` | worst `oo-env` |
|---|---:|---:|---:|---:|---:|---:|
| start (Task 4) | 6.824 | +0.151 | +0.323 | 0.48 | −0.0065 | −0.0129 |
| floor subframes voiced (scale 0.5) | 6.799 | +0.268 | +0.313 | 0.37 | −0.0096 | −0.0129 |
| floor scale 0.6 | 6.793 | +0.246 | +0.261 | 0.45 | −0.0091 | −0.0129 |
| unvoiced −0.7 dB | 6.765 | +0.237 | +0.263 | 0.34 | −0.0092 | −0.0126 |
| post filter (0.93/0.87) | 5.825 | +0.254 | +0.442 | 0.32 | −0.0092 | −0.0071 |
| 512-point band sums | 5.812 | +0.263 | +0.435 | 0.46 | −0.0064 | −0.0070 |

That passed every tune mark, `same-bits` included (limit 5.833). Scored
once on the held-out clips, it passed `same-bits` (5.61 against 5.82) but
**failed `oo-env` on `LJ007-0169`** (gap −0.0252 against −0.020; +0.0005
after Task 4), a mark that passed before this task. Nothing on the tune
clips pointed at a cause (`oo-env` improved there), and the held-out clips
may not be used to choose, so the decision went to Rob: **the floor change
was dropped**, as the lead that touches our own encoder's path through
floor frames, and the one whose value (0.6) was tuned rather than
measured.

Without the floor change, the post filter at 0.93/0.87 put `oo-lsd` on the
tune clip `LJ035-0053` at +0.515, over its +0.5 limit (`same-bits` 5.89):
the floor change had been holding that clip back. So **the post filter went
to 0.95/0.90**, the values measured on the steady frames (the best fit in
Step 1), on Rob's ruling, rather than to a newly tuned value.

**Final pass, as committed.** Each row adds one lead to the row above.

| | same-bits | worst `dec-lsd` | worst `oo-lsd` | worst \|`dec-level`\| | worst `dec-env` | worst `oo-env` | kept |
|---|---:|---:|---:|---:|---:|---:|---|
| start (Task 4) | 6.824 | +0.151 | +0.323 | 0.48 | −0.0065 | −0.0129 | |
| post filter (0.95/0.90), above the floor energy | 5.960 | +0.172 | +0.471 | 0.56 | −0.0064 | −0.0128 | yes |
| unvoiced −0.7 dB | 5.943 | +0.170 | +0.466 | 0.41 | −0.0066 | −0.0128 | yes |
| 512-point band sums | **5.936** | +0.196 | +0.465 | 0.46 | −0.0064 | −0.0129 | yes |
| absolute removal of weak harmonics (0.5 sample units) | 6.276 (from 5.960) | | | | | | no |
| `BASS_GAIN` at the re-measured 1.64 dB | (with the floor change: 5.808) | | | | −0.0090 | | no |

So on the tune clips `same-bits` ends at 5.936 dB, **0.103 dB over its
limit of 5.833**; every other tune mark passes. The mark is defined on the
held-out clips, where it passes (below), so the `same-bits` test stays
active. What each lead was worth on the tune clips: the post filter
−0.864 dB, the unvoiced gain −0.017, the band sums −0.007; the dropped
floor change was worth about −0.08 (5.894 → 5.812 with the filter at
0.93/0.87).

**Which subframes the post filter applies to.** Tried with the post filter
at 0.85/0.75, before the other leads: all subframes 5.946; voiced only
5.925; unvoiced only 6.842; all but floor-energy subframes 5.862. Applying
it to floor subframes made those 333 frames worse (frame LSD 8.0 → 8.9), so
it applies to every subframe above the floor energy, voiced or unvoiced.

**The post filter's values.** Scanned during the first pass (with the floor
change, band sums and unvoiced gain in place):

| `γ` (poles) / `β` (zeros) | 0.90/0.84 | 0.95/0.90 | 0.97/0.92 | 0.94/0.88 | 0.93/0.87 | 0.92/0.85 |
|---|---:|---:|---:|---:|---:|---:|
| tune `same-bits` (dB) | 5.852 | 5.856 | 5.846 | 5.799 | 5.812 | 5.771 |
| worst tune `oo-lsd` gap (limit +0.5) | +0.406 | +0.415 | +0.498 | +0.466 | +0.435 | +0.528 |

Stronger filters bring us closer to `c2dec` but move our own encoder's
path further from the original speech (`oo-lsd` on `LJ035-0053`). The
committed values are the steady-frame fit, 0.95/0.90.

With the first pass's code (the filter at 0.93/0.87, the floor change in
place), the steady-row fit's RMS d was about 0.55 dB at pitch 20 (from
1.02) and 0.57 dB at pitch 64 (from 1.05). Those are not the committed
code's figures. The floor change does not enter them (floor frames are not
in those rows), but the filter values do. For the committed 0.95/0.90 with
the band sums, Step 1's fit gives 0.57 dB at pitch 20; pitch 64 was not
measured at those values.

### What was changed (`src/synth.rs`)

1. `band_powers` sums the envelope's power over each harmonic's band on a
   512-point grid (`ENVELOPE_GRID`), with rounded band edges, and divides
   by the nominal width `Wo`. It replaces the 2,048-point band average. The
   FFT (`fft_radix2`) now takes any power-of-two length. A band is cut
   short at π but still divided by the full width, so when the top
   harmonic's band reaches past π that harmonic comes out low, by up to
   about 3 dB (half its band below π). The top harmonic is always within
   `Wo` of π, at 3.6 kHz or above, outside the 300 to 3,400 Hz band the LSD
   marks score. This was not measured against `c2dec`; it is noted here so
   it is not mistaken for a property of the reference.
2. `post_filter` gives each harmonic the gain `|A(e^{jω}/β)| / |A(e^{jω}/γ)|`
   (`POST_POLE` = 0.95, `POST_ZERO` = 0.90), and the minimum phase that
   `lpc_response` used to give, from one shared set of `cos`/`sin` terms. In
   every subframe above the floor energy the harmonics are multiplied by it
   and rescaled to their power before the filter.
3. Unvoiced subframes above the floor energy are multiplied by
   `UNVOICED_GAIN` = 0.923 (−0.7 dB).

Floor-energy subframes are unchanged from Task 3 (noise at half amplitude,
phase restart).

The decoder is faster: the 512-point FFT replaces the 2,048-point one, so
release decoding went from 47× to 182× real time.

### Results

Same-bits LSD per clip, dB:

| Tune clip | before | after |
|---|---:|---:|
| `2078_142845_000044_000001` | 7.45 | 6.54 |
| `251_137823_000031_000001` | 7.39 | 6.31 |
| `3000_15664_000010_000001` | 7.59 | 6.46 |
| `3853_163249_000098_000000` | 6.91 | 6.14 |
| `7976_105575_000005_000000` | 7.00 | 6.12 |
| `LJ017-0215` | 6.18 | 5.28 |
| `LJ035-0053` | 6.08 | 5.48 |
| `LJ042-0139` | 6.43 | 5.59 |
| `p297_028_mic2` | 6.50 | 5.63 |
| `p316_279_mic2` | 6.70 | 5.79 |
| mean (limit 5.833) | 6.824 | 5.936 (fails) |

On the tune clips every other mark passes (`pass-marks -- .. --set tune`):
worst `oo-lsd` 9.25 against 9.28 dB (`LJ035-0053`), worst `oo-env` 0.956
against 0.948 (`LJ042-0139`).

The held-out clips were only scored, and chose nothing:

| Held-out clip | after |
|---|---:|
| `LJ007-0169` | 6.31 |
| `LJ008-0071` | 5.71 |
| `p271_397_mic2` | 5.77 |
| `p308_340_mic2` | 4.83 |
| `p317_197_mic2` | 5.88 |
| mean (limit 5.82; 6.67 before) | 5.70 |

Every held-out mark passes, `same-bits` included: worst `oo-lsd` 8.85
against 9.22 dB (`LJ008-0071`), worst `oo-env` 0.960 against 0.947
(`p317_197_mic2`; `LJ007-0169` is back at −0.0001).

### Constants

| Constant | Value | What it does | How it was reached |
|---|---|---|---|
| `ENVELOPE_GRID` | 512 | grid for the band sums | measured: the 1.25 dB pattern at multiples of 250 Hz |
| `POST_POLE` (`γ`) | 0.95 | post filter pole radius | measured: best fit to `c2dec`'s harmonics on 90 steady spectrum rows |
| `POST_ZERO` (`β`) | 0.90 | post filter zero radius | as `POST_POLE` |
| `UNVOICED_GAIN` | 0.923 (−0.7 dB) | level of unvoiced subframes above the floor | measured: −0.6 to −0.7 dB on steady unvoiced frames |

## A steady tone at the lowest energy index

### The problem

astar sent a steady 1 kHz test tone (1,600 RMS) from one station to
another, both running this vocoder, and it faded to silence within about
a second.

Our encoder sends a pure tone at energy index 0 from its second frame on,
because a pure sine leaves almost no LPC residual. That is a fair reading
of the model: `c2dec` plays our bits steadily. Our decoder, though, reads
index 0 as "level unknown" and lets a floor subframe borrow only the level
of the last subframe above the floor, lowered by `HOLD_DECAY_DB` (0.5 dB)
for each floor subframe since (see [The hold's decay](#the-holds-decay)).
That decay is the garbage protection. It fired on the tone too, because
nothing told a steady tone from a run of random frames.

### What was changed

A steady tone and garbage differ in one obvious way: the tone's spectrum
stays the same from frame to frame, and random frames' spectra don't. So
`SynthesizerState::synthesize` now calls a frame **steady** when at least
`STEADY_LSP_COUNT` = 5 of its 10 decoded LSPs are within `STEADY_LSP_TOL`
= 0.03 rad of the previous frame's. Floor subframes from a steady frame
leave the held level alone; other floor subframes still lower it by
`HOLD_DECAY_DB`. The hold is still a ceiling, not a target, so a steady
quiet frame stays as quiet as its own envelope makes it. A stream that
starts at index 0 has no held level and is unchanged. The 1600 bit/s mode
gets the same rule for free: `synthesize_1600` decodes its two halves
through `synthesize`, which compares each half with the one before.

### Choosing the two values

The plan started from 6 LSPs within 0.03 rad. The decoded LSPs of the
tone, compared frame by frame, show why 6 is one too many. On frames 2 to
63 almost every LSP repeats exactly. From frame 64 on, the five lowest
still repeat exactly (moves of 0.000) on every frame, but the sixth starts
to wander with the top four, by up to 0.216 rad. With 6, those frames were
not steady and the tone faded again from frame 64. With 5, every tone
frame is steady.

On random frames (20,000 xorshift frames, each compared with the one
before), the number of LSPs within 0.03 rad was:

| LSPs within 0.03 rad | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7+ |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| random frames | 9,930 | 6,691 | 2,525 | 695 | 132 | 22 | 5 | 0 |

So 0.14% of random frames count as steady with 5 (0.03% with 6). A stray
steady frame only pauses the decay for two subframes, and the garbage tests
in `tests/decoder_safety.rs` (`quiet_garbage_settles_after_loud_frames`,
`quiet_garbage_stays_quiet`, `decoder_recovers_after_garbage`) pass with no
bound changed. One frame repeated over and over now counts as steady and
keeps the held level. That is deliberate: it is a steady signal, and the
hold never exceeds the level of the last subframe above the floor.

The tolerance stayed at 0.03 rad. The tone's steady LSPs move by exactly 0,
and the smallest move seen on the wandering ones is 0.0196 rad (25 Hz), so
any tolerance from 0 up to just under 0.039 gives the same result on the
tone.

### The test tone must be computed precisely

The new unit test, `steady_sine_keeps_its_level` in `src/lib.rs`, encodes
and decodes 150 frames of a 1 kHz sine at 1,600 RMS and requires every
frame from frame 10 on to be at least 400 RMS. The sine's phase is computed
in f64. In f32, `2π·1000·n/8000` loses enough precision by n = 24,000 that
the encoder's LSPs start to drift (a 1 kHz tone repeats exactly every 160
samples, so a clean one gives identical frames). With the f32 tone even
`c2dec` dips below the bound when playing our bits (minimum 391 RMS), so
it would not have been a fair test.

Per-frame RMS, every 10th frame from frame 0 (f64 tone, our encoder):

| decoder | 0 | 10 | 20 | 30 | 40 | 50 | 60 | 70 | 80 | 90 | 100 | 110 | 120 | 130 | 140 | min from frame 10 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| ours, before | 472 | 271 | 83 | 42 | 18 | 20 | 11 | 21 | 17 | 20 | 16 | 17 | 19 | 14 | 16 | 11 |
| ours, after | 472 | 677 | 628 | 1,057 | 892 | 1,018 | 539 | 1,051 | 869 | 986 | 806 | 865 | 950 | 713 | 821 | 423 |
| `c2dec` on our bits | 194 | 1,415 | 1,424 | 1,437 | 1,443 | 1,434 | 1,420 | 1,419 | 1,431 | 1,444 | 1,447 | 1,436 | 1,423 | 1,423 | 1,436 | 1,414 |

After the change the held level is flat for the whole run. What still
varies frame to frame is the floor subframe's own synthesis: it uses random
phases on 50 Hz-spaced harmonics, and only the few harmonics near the
tone's sharp envelope peak carry the energy, so their sum's RMS swings over a
9.1 dB range. That is why we play the tone at 423 to 1,199 RMS (from
frame 10 on) where `c2dec` plays it at about 1,430, and why the margin
over the 400 bound is small (frame 44, 423). Making floor subframes on a steady tone play
steadily would be a separate change to the floor synthesis.

With the f32 tone, whose upper LSPs drift, the hold still stays flat (every
frame keeps 5 matching LSPs), but the envelope's own gain falls as the
drifting LSPs spread the peak, and our output sags to 155 to 799 RMS from
frame 64 on (`c2dec`: 391 to 1,041).

### Results

The held-out pass marks are unchanged, every value to the last digit. On
the tune clips two values move slightly: `dec-lsd` worst 9.49 → 9.47 dB,
and `same-bits` mean 5.94 → 5.93 dB (still above its 5.83 limit on the
tune clips, as before this change).

## Re-running the harmonic measurements

The steady-frame measurements behind `POST_POLE`, `POST_ZERO`,
`ENVELOPE_GRID`, `UNVOICED_GAIN`, `BASS_GAIN`, `H1_GAIN` and `H1_EDGE`
were made by throwaway probes in Tasks 4 and 5. Their method is now
committed as `tools/src/harmonics.rs` and the bin
`tools/src/bin/harmonic-compare.rs`, so anyone can run them again against
`c2dec`, for example after Homebrew ships a new `codec2`. The tool sends a
frame 50 times through both decoders (`c2dec` with `--nopf`, which changes
nothing at 3200 bit/s), Hann-windows the last 4,000 samples, and takes the
DFT at each harmonic of the frame's pitch, scaled so a sinusoid of
amplitude `A` reads `A`. Harmonics under amplitude 1.0 on either side are
left out of every comparison.

The tool measures the decoder as it is now, with every constant in place,
so a constant that still fits shows up as a small difference, not as the
original step. It cannot switch a constant off (that would need a change
in `src/`); where a constant's own size is wanted, it prints `c2dec`'s
harmonics on their own as well.

```sh
cd tools
cargo run --release --bin harmonic-compare -- frame [--voicing 11] [--pitch N] [--energy N] [--lsp a,b,...]
cargo run --release --bin harmonic-compare -- rows [--pitch 20] [--energy 24]
cargo run --release --bin harmonic-compare -- lsp
```

`frame` prints one frame's harmonics, ours and `c2dec`'s, and a summary;
its defaults are `sweep_frames::base_frame()`. `rows` runs the steady-row
fit of Task 5, Step 1. `lsp` is the spectrum table check of
`field-sweeps.md` ("The harmonic comparison as a test").

What each constant's measurement gives today (2026-12-18, at the
committed decoder):

| Constant | Command | Today |
|---|---|---|
| `H1_EDGE`, `H1_GAIN` | `frame --pitch 36`, `--pitch 37` | `c2dec`'s first harmonic against harmonics 2 to 4: −29.6 dB at 148.4 Hz (pitch 36), +0.5 dB at 151.2 Hz (pitch 37); ours −28.9 and +0.6 dB |
| `ENVELOPE_GRID` | `frame --pitch 0 --lsp 9,9,9,9,9,9,9,9,9,9` | every fifth harmonic above its neighbours: `c2dec` +1.35 dB, ours +1.19 dB (the 4-against-3 grid points give 1.25) |
| `UNVOICED_GAIN` | `frame --voicing 00 --energy 2` (and 4, 16) | RMS `c2dec` 28.4, 40.9, 357.6; ours 28.4, 40.8, 353.0 (0.00, −0.04, −0.11 dB) |
| `BASS_GAIN` | `rows` | the step below 1 kHz left over, `c2dec` − ours: −0.08 dB at pitch 20, energy 24 (−0.16 at `--energy 16`, −0.12 at `--pitch 64`), so `c2dec`'s step is about 1.8 dB against our 1.87 |
| `POST_POLE`, `POST_ZERO` | `rows` | RMS left over after a free level per row and the step: 1.11 dB with no post filter, 0.62 dB at the committed 0.95/0.90 (pitch 20, energy 24); 1.76 and 1.46 dB at `--pitch 64` |

**Where today's figures differ from the tables above.** The post filter's
fit does not come out quite as Task 5 reported it, and anyone re-running
it should know by how much:

- The fit at the committed 0.95/0.90 is 0.62 dB at pitch 20, energy 24,
  against Task 5's 0.57 dB, and with no post filter 1.11 against 1.02 (that
  1.02 was measured before the band sums). The tool uses 87 rows and 2,945
  harmonics where Task 5 reports 90 rows and 2,836: it leaves out the three
  rows whose spectrum values are out of order under our tables
  (`sweep::lsp_in_order`), and the probe's rule for which harmonics to
  count was not recorded. So the figures are close but not the same
  measurement.
- In the tool's scan the best value is not 0.95/0.90 but 0.92/0.85
  (0.58 dB), with 0.93/0.87 and 0.94/0.88 at 0.59 and 0.90/0.84 at 0.60.
  All lie within 0.04 dB of the committed values, which is the shallow
  valley along `γ − β` ≈ 0.05 to 0.1 that Task 5 described. This does not
  change the constants: the committed values were chosen on Rob's ruling
  as the steady-frame fit, stronger filters fail `oo-lsd` on the tune clip
  `LJ035-0053` (Step 2's scan), and no constant was changed by this
  re-run.
- At `--pitch 64` (17 harmonics a row, 1,339 in all) the fit is much
  worse: 1.46 dB at the committed values, against about 0.57 dB that Task 5
  reports for its first pass at pitch 64. The scan is just as flat there
  (1.44 to 1.46 dB from 0.90/0.84 to 0.97/0.92). Some rows of that set are
  far apart in level (with field 0 at index 0, ours is about 6 dB louder
  than `c2dec` on every harmonic), which the free row level absorbs; what
  is left over was not isolated. It is recorded here as found, not
  explained.
- A candidate filter in the scan is applied to our committed decode by
  swapping the committed filter's gain for the candidate's at each
  harmonic (the formula of `post_filter`, rebuilt in `tools/` from the
  crate's public `lsp_to_lpc`). Each row's level is free in the fit, so
  the filter's power rescaling drops out.
- The `BASS_GAIN` step reads about 1.8 dB here, where Task 5 read about
  1.64 dB with the first pass's code (filter 0.93/0.87). With 0.93/0.87 in
  this tool's scan the step left over is −0.17 dB, about 1.70 dB. The
  difference from Task 5 is again within the uncertainty of an
  unrecorded harmonic selection.

