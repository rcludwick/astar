# Parameters

**Written:** 2026-12-18 18:25 MST
**Last updated:** 2026-12-21 01:05 MST — the constants of the small decoder's `shape`

Open `src/synth.rs` and you will find lines like `const BASS_GAIN: f32 =
1.24;`. Nothing in the 3200 bit/s format says the bass should be raised by
1.24, so someone picked that number. This file says, for every number of
that kind in `src/` and `micro/src/`, what it does and how it was picked,
so that nobody has to guess whether a value was measured, tuned, or simply
carried over.

A value's **source** is one of four things:

- **a table** in `docs/measurements/tables/`, measured from `c2dec`;
- **a section of `decoder-tuning.md`**, where a decoder change was chosen
  by measurement in phase 2;
- **an archived probe** in `docs/measurements/archive/m17-interop/`, the
  first session's harness (2026-11-28), which has the value or a sweep
  over it;
- **inherited from the first session, not re-derived**: the value was in
  the vocoder as it stood on 2026-12-17 (commit `1ec3752`) and no record
  of how it was reached survives. Some of these have since been checked
  by a pass mark; the row says so where that is the case.

The root test `tests/parameters_documented.rs` reads `src/*.rs` and the
small decoder's `micro/src/*.rs`, collects every `const NAME: <numeric
type> = ...`, and fails if a name that is not on that folder's
format-constants allowlist has no row here with the name in the first
column and its file in the second, both in backticks. Numbers written inline in the code, such as the voicing
classifier's weights, are listed in their own section below; the test
cannot see those, so that section has to be kept up to date by hand.

## A note on the first session's values

The first session tuned its encoder by agreement with `libcodec2`'s bits.
Its archived `train_bench_all.rs` scores a configuration by the share of
bits, voicing decisions and pitch indices that match the reference
encoder, and its seed configuration holds the same pitch-search weights
and voicing weights the encoder uses today. This repository's rule is that
agreement with `c2enc`'s bits is a diagnostic and never a goal, so the
values marked *inherited* below, and the encoder ones in particular, were
reached in a way the rule now forbids. They have not been re-tuned; they
are recorded as they are. Re-deriving them against the pass marks (which
score speech, not bits) is open work.

## Format constants

These are fixed by the 3200 bit/s format, or follow from it. They are the
test's allowlists and need no source, but the ones a table confirms are
noted.

| Constant | File | Value | What it is | Checked by |
|---|---|---|---|---|
| `FRAME_SAMPLES` | `synth.rs` | 160 | samples in a 20 ms frame at 8 kHz | format |
| `FRAME_SAMPLES_1600` | `synth.rs` | 320 | samples in a 40 ms `MODE_1600` frame | format |
| `SUBFRAME_SAMPLES` | `synth.rs` | 80 | samples in a 10 ms subframe | format |
| `LPC_ORDER` | `lpc.rs` | 10 | LPC order, one LSP per spectrum field | format; `lsp.tsv` has ten fields |
| `SAMPLE_RATE` | `quant.rs` | 8000.0 | sample rate in Hz | format |
| `P_MIN`, `P_MAX` | `quant.rs` | 20.0, 160.0 | shortest and longest pitch period, samples | `pitch.tsv` (`pitch_table_matches_reference`) |
| `WO_MIN`, `WO_MAX` | `quant.rs` | 2π/160, 2π/20 | the pitch field's range in rad/sample | `pitch.tsv` |
| `WO_BITS`, `WO_LEVELS` | `quant.rs` | 7, 128 | pitch field width and level count | format |
| `E_BITS`, `E_LEVELS` | `quant.rs` | 5, 32 | energy field width and level count | format |
| `E_MIN_DB`, `E_MAX_DB` | `quant.rs` | −10.0, 40.0 | the energy field's range in dB | `energy.tsv` (`energy_table_matches_reference`) |
| `ORDER` | `micro/src/fields.rs` | 10 | LSPs in a frame | format; `lsp.tsv` has ten fields |
| `PITCH_LOWEST`, `PITCH_STEP` | `micro/src/fields.rs` | 26,843,546 and 1,468,006 | 50 Hz, and a 128th of the way from 50 to 400 Hz, in units of 2^-32 turn per sample | `micro/tests/fields.rs`, against `src/` |
| `LSP_UNIT`, `LSP_UNITS_IN_BAND` | `micro/src/fields.rs` | 13,421,773 and 160 | 25 Hz in units of 2^-32 turn per sample, and how many of them make 4 kHz | `micro/tests/fields.rs`, against `src/` |
| `MAX_HARMONICS`, `STEP_SAMPLES` | `micro/src/harmonics.rs` | 79 and 160 | harmonics below 4 kHz at 50 Hz, and samples in a 10 ms step with its overlap | format |
| `UNVOICED_PITCH` | `micro/src/harmonics.rs` | 26,843,546 | 50 Hz again, the pitch of every unvoiced step, as `WO_MIN` in `src/` | format |
| `BAND_TOP`, `HALF_TURN`, `QUARTER_TURN` | `micro/src/fields.rs`, `micro/src/maths.rs` | 2^31, 2^31, 2^30 | 4 kHz, half a turn and a quarter turn | units |
| `FRAME_SAMPLES`, `HOP_SAMPLES` | `micro/src/decoder.rs` | 160 and 80 | samples in a 20 ms frame, and from one 10 ms step to the next | format |
| `ONE` | `micro/src/shape.rs` | 65,536 | 1, with 16 fractional bits | units |

## Decoder constants

Seven of these were measured on steady frames, harmonic by harmonic
against `c2dec`: `H1_EDGE`, `H1_GAIN`, `POST_POLE`, `POST_ZERO`,
`UNVOICED_GAIN`, `ENVELOPE_GRID` and `BASS_GAIN`. That measurement is
committed as the `tools/` bin `harmonic-compare`
(`cd tools && cargo run --release --bin harmonic-compare -- frame|rows|lsp`),
so it can be re-run. `decoder-tuning.md`, "Re-running the harmonic
measurements", gives the command for each constant and what it reads
today, including where today's figures differ from the ones the values
were chosen with.

| Constant | File | Value | What it does | How the value was reached |
|---|---|---|---|---|
| `SYNTH_GAIN` | `synth.rs` (in `synthesize_subframe_ola`) | 1.135 | overall output gain from the internal scale back to PCM | inherited, not re-derived. Task 4 checked it rather than change it: a steady voiced `base_frame` decoded within +0.1 dB of `c2dec` at energy indices 3 to 30, and raising the gain instead of adding the bass shelf cost 0.6 dB of same-bits LSD (`decoder-tuning.md`, Envelope correlation, What was changed) |
| `TILT_B` | `synth.rs` | 0.16 | coefficient of a one-pole high-frequency de-emphasis on the harmonic amplitudes | inherited, not re-derived |
| `PCM_TO_INTERNAL` | `synth.rs` | 1/22.627417 (1/√512) | scale from 16-bit PCM to the internal scale the energy field is on; the decoder divides by it on the way out | inherited, not re-derived; the comment's reason is the 512-point FFT normalisation of the energy field. The decoder's level against `c2dec` is checked by the `dec-level` mark, the encoder's energy index by the `oo-*` marks |
| `FLOOR_ENERGY` | `synth.rs` | 0.32 | excitation RMS at or below which a subframe is a floor-energy subframe | inherited as the inline floor threshold 0.32 and named in Task 3 (`decoder-tuning.md`, Garbage frames and mixed voicing). Its job is fixed by the format: energy index 0 decodes to 0.316 and index 1 to 0.376 (`energy.tsv`), and 0.32 separates them; any value between the two gives the same decoder |
| `OUTPUT_CEILING_DB` | `synth.rs` | 53.0 | ceiling on a subframe's level above the floor energy | `decoder-tuning.md`, Garbage frames and mixed voicing, How the two ceilings were chosen |
| `FLOOR_GAIN_CEILING_DB` | `synth.rs` | 14.0 | ceiling on the envelope gain of a floor-energy subframe with no louder level to borrow | `decoder-tuning.md`, Garbage frames and mixed voicing, How the two ceilings were chosen |
| `HOLD_DECAY_DB` | `synth.rs` | 0.5 | how fast the level a floor-energy subframe may borrow dies away, dB per subframe, in frames that are not steady (steady frames keep the level) | `decoder-tuning.md`, Garbage frames and mixed voicing, The hold's decay |
| `STEADY_LSP_COUNT` | `synth.rs` | 5 | how many of a frame's 10 decoded LSPs must match the previous frame's (within `STEADY_LSP_TOL`) for the frame to count as steady, so its floor subframes keep the held level | measured: a steady 1 kHz tone keeps 5 LSPs identical on every frame (the plan's 6 failed once the sixth began to wander); 0.14% of random frames pass (`decoder-tuning.md`, A steady tone at the lowest energy index) |
| `STEADY_LSP_TOL` | `synth.rs` | 0.03 rad | how far a decoded LSP may move from the previous frame's and still count as matching | the plan's starting value, kept: just over the smallest LSP move seen on the tone (0.0196 rad, 25 Hz), and the tone's steady LSPs move by exactly 0 (`decoder-tuning.md`, A steady tone at the lowest energy index) |
| `BASS_EDGE` | `synth.rs` | 1 kHz (2π·1000/8000 rad/sample) | harmonics below it get `BASS_GAIN` | measured: the step lies between 942 and 1,047 Hz (`decoder-tuning.md`, Envelope correlation, What was changed, and its Constants table) |
| `BASS_GAIN` | `synth.rs` | 1.24 (+1.87 dB) | amplitude gain below `BASS_EDGE` | measured: the step is 1.45 to 2.42 dB, typically 1.9 (Task 4). Re-measured in Task 5 at about 1.64 dB and left at 1.24 (`decoder-tuning.md`, Shaping the spectrum like the reference, Step 1) |
| `H1_EDGE` | `synth.rs` | 150 Hz (2π·150/8000 rad/sample) | a first harmonic below it is cut | measured: cut at 148 Hz, not at 151 Hz (`decoder-tuning.md`, Envelope correlation) |
| `H1_GAIN` | `synth.rs` | 0.0355 (−29 dB) | amplitude gain on a first harmonic below `H1_EDGE` | measured: +27.4 dB (ours − `c2dec`) on that harmonic against −1.8 dB on its neighbours (`decoder-tuning.md`, Envelope correlation) |
| `POST_POLE` | `synth.rs` | 0.95 | pole radius `γ` of the post filter `A(z/β) / A(z/γ)` | measured: the best fit of the filter to `c2dec`'s harmonics on 90 steady spectrum rows (`decoder-tuning.md`, Shaping the spectrum like the reference, Step 1). A tuned 0.93/0.87 was tried in the first pass of Step 2 and dropped with the floor change |
| `POST_ZERO` | `synth.rs` | 0.90 | zero radius `β` of the post filter | as `POST_POLE` |
| `UNVOICED_GAIN` | `synth.rs` | 0.923 (−0.7 dB) | amplitude gain on unvoiced subframes above the floor energy | measured: `c2dec` is 0.6 to 0.7 dB quieter on steady unvoiced frames (`decoder-tuning.md`, Shaping the spectrum like the reference, Step 1) |
| `ENVELOPE_GRID` | `synth.rs` | 512 | points of the grid the envelope's power is summed over, per harmonic band | measured: the 1.25 dB pattern at multiples of 250 Hz at a 50 Hz pitch (`decoder-tuning.md`, Shaping the spectrum like the reference, Step 1) |
| `STEPPED_PHASE_MIN` | `synth.rs` | 1e-4 | `\|A\|²` at or below which a harmonic's phase is worked out afresh, because the faster stepped arithmetic is not accurate enough there | a rounding guard, not tuned for sound: every value from 1e-7 to 1e-3 gave the same agreement with the slower decoder it replaced (`speed.md`, Random frames) |

## Encoder constants

| Constant | File | Value | What it does | How the value was reached |
|---|---|---|---|---|
| `ANALYSIS_WINDOW` | `synth.rs` | 400 | samples of history the encoder keeps: 240 of lookback and the 160 of the current frame | inherited, not re-derived; follows from the pitch and LPC windows' placement |
| `PITCH_WINDOW` | `synth.rs` | 320 | samples in each subframe's pitch and voicing window | inherited, not re-derived |
| `LPC_WINDOW` | `synth.rs` | 280 | samples in the Hann window for LPC, LSPs and the energy | inherited, not re-derived. The archived `probe_tune.rs` swept window shape and centre on a 240-sample window, scored by agreement with `libcodec2`'s LSP and energy indices; 280 is not in that sweep |
| `FFT_SIZE` | `fft.rs` | 2048 | FFT length for the encoder's pitch and voicing spectra (3.9 Hz per bin) | inherited, not re-derived; the archived pitch benches (for example `bench_harness_shr.rs`) work on the same 2,048-point spectrum |
| `HALF_BINS` | `synth.rs` | `FFT_SIZE / 2` (1024) | the bins from 0 to 4 kHz | derived from `FFT_SIZE` |
| `LOW_BINS` | `synth.rs` | 512 | the bins up to 2 kHz that the coarse pitch search and its energy normaliser use | inherited, not re-derived |
| `SHS_DECAY` | `synth.rs` (in `subharmonic_sums`) | 0.93 | per-harmonic decay of the subharmonic-summation weights | inherited, not re-derived; the seed configuration in the archived `train_bench_all.rs` has it (`shs_r`) |
| `CONT_SIGMA` | `synth.rs` (in `coarse_nlp_shs_ac_wo`) | 0.045 rad/sample | width of the Gaussian bonus for staying near the previous pitch | inherited, not re-derived |
| `FINE_RADIUS` | `synth.rs` (in `fine_comb_wo`) | 3 | pitch indices either side of the coarse pick that the fine search tries | inherited, not re-derived; the seed configuration in `train_bench_all.rs` has it (`fine_r`) |
| `MIN_LAG`, `MAX_LAG` | `synth.rs` (in `compute_lag_autocorr`) | 18, 162 | the lags the pitch search's autocorrelation covers, a little past the format's periods of 20 to 160 so that interpolation at the ends has a neighbour | inherited, not re-derived; written inline until they were named when the encoder was made faster |
| `LANES` | `synth.rs` (in `compute_lag_autocorr`) | 16 | products of the autocorrelation added up side by side | for speed only; it changes nothing but the rounding (`speed.md`, What was changed in the encoder) |
| `ROOT_STEPS` | `lpc.rs` | 256 | steps from 0 to π in which the encoder looks for LSPs | inherited, not re-derived; written inline until it was named when the encoder was made faster |
| `BW_EXPANSION` | `lpc.rs` | 0.994 | bandwidth expansion of the LPC coefficients, `a[k]·0.994^k` | archived probe: `probe_tune.rs` swept 1.000, 0.996, 0.994 and 0.990, scored by agreement with `libcodec2`'s LSP and energy indices (see the note above) |
| `MIN_LSP_SEP` | `lpc.rs` | 0.01 rad (12.7 Hz) | smallest gap kept between neighbouring LSPs, in the encoder and the decoder | inherited, not re-derived. Task 3 measured how often garbage frames hit it (`decoder-tuning.md`, Garbage frames and mixed voicing) but did not change it. |
| `MIN_LSP_SEP` | `micro/src/fields.rs` | 6,835,653 of 2^32 turns per sample | the same gap in the small decoder | the value above in turns; `micro/tests/fields.rs` checks that the two agree |

## The small decoder's own constants

`micro/` does the same sums as `src/` in whole numbers, so its constants
are the ones above in other units, or choices about arithmetic. These
choices change how close it comes to exact arithmetic and how long it
takes, not what it aims for. The errors are in `micro-timing.md`.

| Constant | File | Value | What it does | How the value was reached |
|---|---|---|---|---|
| `POINTS` | `micro/src/harmonics.rs` | 256 | points worked out for one turn of the pitch, between which samples are blended | the smallest power of two above 2 × 79, which is the least that can hold 79 harmonics |
| `PAIRS` | `micro/src/harmonics.rs` | `POINTS / 2` (128) | complex numbers in the transform | derived from `POINTS` |
| `GRID_STEPS` | `micro/src/envelope.rs` | 256 | steps of the envelope's grid from 0 to 4 kHz | half of `ENVELOPE_GRID` above |
| `GRID_SHIFT` | `micro/src/envelope.rs` | 23 | 2^23 is one step of that grid, a 512th of a turn | derived from `ENVELOPE_GRID` |
| `LARGEST`, `LARGEST_UP` | `micro/src/envelope.rs` | 6,250,000 and 4 | the largest `1/\|A\|²`, 6,250,000 × 2^4 = 10^8 | the 1e-8 floor of `band_powers` in `src/synth.rs` (Numerical floors, below) |

`micro/src/shape.rs` and `micro/src/decoder.rs` copy these from `src/`.
Gains, ceilings and the decay are base-2 logarithms with 16 fractional bits: a gain `g` is
`65,536 · log2(g)`. `micro/tests/parameters.rs` works each one out from
astar's row above and fails if they differ.

| Constant | File | Value | What it does | How the value was reached |
|---|---|---|---|---|
| `FLOOR_ENERGY` | `micro/src/shape.rs` | 20,971 | the highest energy of a floor step, with 16 fractional bits | `FLOOR_ENERGY`, 0.32, rounded down, because the comparison includes it |
| `FLOOR_GAIN` | `micro/src/shape.rs` | −65,536 | the amplitude of a floor step, half | `floor_scale`, 0.5 (Decoder floor-energy synthesis, below) |
| `FLOOR_GAIN_CEILING` | `micro/src/shape.rs` | 152,394 | ceiling on the envelope's gain in a floor step | `FLOOR_GAIN_CEILING_DB`, 14 dB |
| `OUTPUT_CEILING` | `micro/src/shape.rs` | 576,921 | ceiling on any other step's level | `OUTPUT_CEILING_DB`, 53 dB |
| `HOLD_DECAY` | `micro/src/shape.rs` | 5,443 | what an unsteady floor step takes off the held level | `HOLD_DECAY_DB`, 0.5 dB |
| `STEADY_LSP_COUNT` | `micro/src/shape.rs` | 5 | LSPs that must stay for a frame to be steady | `STEADY_LSP_COUNT` |
| `STEADY_LSP_TOL` | `micro/src/shape.rs` | 20,506,958 of 2^32 turns per sample | how far an LSP may move and still count as staying | `STEADY_LSP_TOL`, 0.03 rad |
| `BASS_EDGE` | `micro/src/shape.rs` | 536,870,912 of 2^32 turns per sample | harmonics below it get `BASS_GAIN` | `BASS_EDGE`, 1 kHz |
| `BASS_GAIN` | `micro/src/shape.rs` | 20,338 | gain below `BASS_EDGE` | `BASS_GAIN`, 1.24 |
| `H1_EDGE` | `micro/src/shape.rs` | 80,530,637 of 2^32 turns per sample | a first harmonic below it is cut | `H1_EDGE`, 150 Hz |
| `H1_GAIN` | `micro/src/shape.rs` | −315,624 | gain on such a first harmonic | `H1_GAIN`, 0.0355 |
| `UNVOICED_GAIN` | `micro/src/shape.rs` | −7,576 | gain on unvoiced steps above the floor energy | `UNVOICED_GAIN`, 0.923 |
| `OUTPUT_GAIN` | `micro/src/shape.rs` | 306,885 | from the internal scale to 16-bit samples | `SYNTH_GAIN` / `PCM_TO_INTERNAL`, 1.135 · √512 |
| `SEED` | `micro/src/decoder.rs` | 0x6D17_3200 | the number the random generator starts from | the same number (Decoder start-up, below) |
| `START_PITCH` | `micro/src/decoder.rs` | 67,108,864 of 2^32 turns per sample | pitch of the frame a decoder starts from | 125 Hz (Decoder start-up, below) |
| `START_ENERGY` | `micro/src/decoder.rs` | 20,709 | that frame's energy, with 16 fractional bits | 0.316 (Decoder start-up, below) |
| `START_LSP_GAP` | `micro/src/decoder.rs` | 195,225,786 of 2^32 turns per sample | the gap between that frame's evenly spread LSPs | π/11, `default_lsps` in `src/lpc.rs` |

Three tables in `micro/src/tables.rs` also hold chosen values, which the test
cannot see:

- `ZERO_POWERS` and `POLE_POWERS` are the powers of `POST_ZERO` and
  `POST_POLE` above, 0.90 and 0.95.
- `TILT` is the de-emphasis with the coefficient `TILT_B` above, 0.16, as a
  logarithm at 17 frequencies from 0 to 4 kHz. Between them a straight line is
  drawn, which is within 0.01 dB.
- `BLEND` is a Kaiser window 6 points wide, with a shape parameter of 12, in
  32 steps. The window's width and steps were picked on the frames of
  `micro/tests/harmonics.rs` (every 7th frame of the tune clips and 2,000
  random ones) with 56 random starting angles for each: 4 points left some
  steps with an error only 25 dB below the signal, 6 points 44 dB. Shape
  parameters of 11 to 13 did about equally well, and so did 64 steps.

## Values written inline

These numbers are written straight into the code rather than named, so
the test does not check them.

**Voicing classifier** (`synth.rs`, `classify_voicing`). A subframe is
voiced when

`0.58·lh2k + 0.69·lh1k − 5.32·zcr − 7.22·r1_r0 + 0.78·log_rms − 2.36·peak_ratio + 2.14·nlp_prom + 1.04·prev_v + 0.15·other_lh2k > 8.0`

where `prev_v` is ±1 for the previous subframe's decision. A subframe
whose RMS is at or below 1e-3 is unvoiced outright. Source: inherited from
the first session, not re-derived; the nine weights and the 8.0 threshold
are the seed configuration (`vw`, `vbias`) in the archived
`train_bench_all.rs`, which scores by agreement with `libcodec2`'s voicing
bits.

**Voicing features** (`synth.rs`, `voicing_features`, `wave_features` and
`estimate_pitch_and_sub1`). `lh2k` compares 0 to 2 kHz with 2 to 4 kHz,
`lh1k` 0 to 1 kHz with the rest, read every fourth bin of the 2,048-point
spectrum (bins 4 to 1024; for subframe 0 these come from a 512-point
transform, which gives the same bins); `log_rms` is `log10(rms + 1e-4)`;
`peak_ratio` is over the 0 to 1 kHz bins. A pitch window below 1e-4 RMS gets fixed
features (`lh2k` and `lh1k` −20 dB, `log_rms` −4). Inherited, not
re-derived.

**Coarse pitch search** (`synth.rs`, `coarse_nlp_shs_ac_wo` and
`subharmonic_sums`). The score of
each of the 128 pitch levels is

`(0.15·shs + nlp + 0.16·ac) · (1 + cont_amp·exp(−Δω² / (2·CONT_SIGMA²)))`

with `nlp` = NLP at the fundamental + 0.30 × at the 2nd harmonic + 0.13 ×
at the 3rd (bins 12 to 105 only), `shs` summing 5-bin peaks at up to 24
harmonics below `LOW_BINS` minus 0.35 × 3-bin troughs between them, and
`cont_amp` 0.055 after a voiced subframe, 0.016 after an unvoiced one.
Source: inherited, not re-derived; 0.30, 0.13, 0.15, 0.35 and 0.16 are the
seed configuration (`w2`, `w3`, `shs_w`, `tr_w`, `ac_w`) in
`train_bench_all.rs`. 0.055, 0.016 and the 24-harmonic limit are not in
the archive.

**NLP spectrum** (`synth.rs`, `compute_nlp_spectrum`). The squared signal's
spectrum over bins 12 to 106 (about 47 to 414 Hz); 95 is the number of
those bins. Inherited, not re-derived.

**Encoder silence and fallbacks** (`synth.rs`, `AnalyzerState::analyze`
and `estimate_pitch_and_sub1`). An LPC window with energy at or below 1e-6
is digital silence (unvoiced, energy 0, LSPs on the `i·π/10` grid); a
pitch window with RMS at or below 1e-4, or low-band energy below 1e-6,
falls back to pitch index 3. Inherited, not re-derived; they are guards,
not tuned values.

**LPC analysis** (`lpc.rs`). `1e-6` is added to the zero-lag
autocorrelation so silence does not divide by zero; reflection
coefficients are clamped to ±0.99999; the recursion stops when the error
falls to 1e-12. The LSP root search steps over 256 points from 0 to π and
refines each root by 16 bisections. Inherited, not re-derived; all are
numerical guards or resolutions, not tuned against speech.

**Decoder floor-energy synthesis** (`synth.rs`,
`synthesize_subframe_ola`). A floor-energy subframe is synthesised as
noise (random phases on 50 Hz harmonics) at `floor_scale` = 0.5, half
amplitude. Inherited from the first session, not re-derived; Task 3 kept it
(`decoder-tuning.md`, Garbage frames and mixed voicing). Task 5 tried
voicing floor subframes at a scale of 0.6 and dropped the change
(`decoder-tuning.md`, Shaping the spectrum like the reference, Step 2): the
committed code synthesises every floor subframe as noise at 0.5.

**Decoder start-up** (`synth.rs`, `FrameParams::default` and
`SynthesizerState::new`). The decoder starts from an unvoiced frame at
125 Hz with energy 0.316 (energy index 0) and evenly spaced LSPs, and
seeds its phase generator with `0x6D17_3200`. The start-up values are a
neutral silent frame; the seed is arbitrary, chosen only to be
deterministic. Inherited, not re-derived.

**Harmonic count** (`harmonics.rs`). At most 80 harmonics are kept (`clamp(1,
80)` and the 80-long arrays); the count is `ceil(π / Wo) − 1`, which is at
most 79 at the longest period (`decoder-tuning.md`, Garbage frames and
mixed voicing, What was changed, change 2).

**Numerical floors** (`synth.rs`). `|A|²` is floored at 1e-8 in
`band_powers`, the post filter's denominator at 1e-12, and assorted
divisions at 1e-9. These keep the arithmetic finite and are not tuned.

**3200 bit/s spectrum tables** (`quant.rs`, `CodebookProfile::analytical`).
25 Hz steps from 25 to 800 Hz in fields 0, 1, 2 and 6 to 9; in fields 3 to
5, 25 Hz steps up to 200 Hz and then 50 Hz steps to 1,400 Hz. Checked
against `lsp.tsv` by `tests/field_tables.rs`: the layout and steps are
consistent with the reference for fields 0, 1, 2, 6 and 8 and field 5's
25 Hz group, the rest undecided, and the values themselves not yet checked
by an active test (`field-sweeps.md`, Spectrum).

**1600 bit/s tables** (`quant.rs`, `CodebookProfile1600::analytical`). Bit
widths `[4, 4, 4, 4, 4, 4, 3, 3, 3, 3]`, largest steps `[0.55, 0.55, 0.60,
0.65, 0.70, 0.70, 0.75, 0.75, 0.80, 0.80]` rad, spaced by the curve `0.4t
+ 0.6t²`. `MODE_1600` is uncalibrated: inherited, not re-derived, and never
measured against the reference.
