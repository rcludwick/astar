# Field sweeps

A 3200 bit/s frame is 64 bits: two voicing bits, a 7-bit pitch index, a
5-bit energy index and 50 bits of spectrum. To learn how the reference
decoder reads one field, we build a frame where every other field is held
at a fixed middle value, change just that one field, and listen to what
the decoder makes of it.

The reference is the Homebrew `codec2` 1.3.0 program `c2dec`, run as a
separate process by `tools/` (it never links `libcodec2`). The sweep tool
is `tools/src/bin/sweep-fields.rs`; the shared pieces are in
`tools/src/sweep.rs`. Its results are the tables in
`docs/measurements/tables/`, which the root package's
`tests/field_tables.rs` checks our decoder against.

## How every sweep works

**The base frame.** Each sweep starts from `sweep::base_frame()`:

| Field | Index | Meaning in this crate |
|---|---|---|
| voicing | `1 1` | both 10 ms halves voiced |
| pitch | 64 | the middle of the 7-bit range; Wo = 0.1767 rad/sample, a period of 35.56 samples (about 225 Hz) |
| energy | 16 | the middle of the 5-bit range |
| spectrum | `11 11 11 9 9 9 11 11 11 11` | ten line spectral frequencies about 300 Hz apart |

The frame is packed with `bitpack::pack_3200` and
`CodebookProfile::analytical()` (Gray-coded fields).

**A steady signal.** `sweep::steady_frames` repeats the frame 50 times
(one second). The decoder needs a few frames to settle: it smooths its
parameters from one frame to the next and has some delay. So only the last
25 frames (4,000 samples, `sweep::steady_tail`) are measured. Because every
one of those frames is the same, no frame alignment between the reference
and our decoder is needed.

**Post filter off.** Sweeps decode with `c2dec 3200 <in> <out> --energy
--nopf`. Since phase 2 Task 5 our decoder has a post filter of its own,
which cannot be switched off; but at 3200 bit/s `--nopf` was measured to
change nothing in `c2dec`'s output (`decoder-tuning.md`, Task 5, Step 1:
LSD 0.000 on all ten tune clips), so the reference's post filter, whatever
it is, is part of both readings and the sweeps still compare like with
like. (In a side check, run once by a throwaway probe that was not
committed, of the four voicing pairs at pitch index 20, turning the post
filter on gave the same periodicity numbers.)

## Energy

**What was measured.** For each of the 32 energy indices, the base frame
with that index, repeated 50 times, was decoded. `c2dec`'s `--energy` flag
is a debug print: it writes one `Energy: <value>` line per frame to
standard error, with three decimals. The value was the same over all 25
tail frames for every index; that value is the table entry.

**Command.**

```sh
cd tools
cargo run --bin sweep-fields -- .. energy
```

This writes `docs/measurements/tables/energy.tsv` (columns `index`,
`ref_energy`). The tool also checks that the 32 values rise strictly with
the index. If they did not, it would mean we were reading the energy
field from the wrong bit position or with the wrong Gray coding, and the
tool would stop with exit code 1. They do rise strictly.

**Result.** Index 0 prints 0.1, index 16 prints 31.623 and index 31 prints
6978.304. In decibels (10 log10 of the printed value) that is −10 dB,
15 dB and 38.44 dB: each step is 50/32 = 1.5625 dB, starting at −10 dB.
So the printed value is a power, and its square root is exactly what our
`quant::decode_energy` returns. `tests/field_tables.rs`'s
`energy_table_matches_reference` checks `decode_energy(index)²` against
every row, within `0.0006 + 0.002 × ref_energy` (the print has three
decimals).

**Code change.** None. Our table already matched, and the field's bit
position and Gray coding are confirmed by the strictly rising values.

## Voicing

**What was measured.** For each of the four voicing pairs (`v0` is the
first bit of the frame, `v1` the second), the base frame with that pair
was decoded, and the steady tail was tested for a clear period at the base
pitch, 35.56 samples.

**Command.**

```sh
cd tools
cargo run --bin sweep-fields -- .. voicing
```

This writes `docs/measurements/tables/voicing.tsv` (columns `v0`, `v1`,
`ref_periodic`) and prints the numbers behind each row on standard error.

**What "a clear period" means.** The first test tried was the plain one:
does `metrics::steady_period` (the autocorrelation peak) land within 2% of
35.56 samples? That gave the opposite of the truth:

| v0 v1 | `steady_period` | periodicity at 35.56 |
|---|---|---|
| 0 0 | 35.38 | 0.369 |
| 0 1 | 133.24 | 0.341 |
| 1 0 | 35.38 | 0.369 |
| 1 1 | 71.10 | 0.950 |

Two things go wrong. The reference's unvoiced output is still a sum of
harmonics of the pitch; only their phases are scrambled from one short
stretch to the next. So its autocorrelation still peaks, weakly, at the
pitch period. And the voiced output, which repeats almost perfectly, peaks
at twice the period, 71.10 samples: the period is not a whole number of
samples, and 71 is nearer to 2 × 35.56 than 36 is to 35.56.

The peak can land on other multiples too: at pitch index 100 (a period of
24.73 samples) our own voiced output peaks at 98.94, four periods. So
where `steady_period` lands says little here, and the test does not use
it.

Instead the test is `metrics::has_clear_period` (in
`tests/common/metrics.rs`, shared by both packages). It is built on
**periodicity** (`metrics::periodicity`): the normalized autocorrelation
at a given lag, 1.0 for a signal that repeats exactly after that many
samples and near 0 for noise. (For a lag that is not a whole number, it
takes the better of the two whole lags either side.) A signal has a clear
period of P samples when both of these hold:

1. **Periodicity at P is at least 0.8.** The third column above shows the
   gap this measures: 0.95 for voiced, under 0.4 for everything else.
2. **Periodicity at P/2 and at P/3 is below 0.5.** A signal pitched an
   octave up (period P/2) also repeats after P samples, so the first check
   alone would accept it. But it repeats after P/2 as well, and a signal
   truly at P does not. The same goes for P/3.

To check the criterion beyond the one base pitch, it was run once (by a
throwaway probe, not committed) on every fourth pitch index from 0 to 124
and on 127, for all four voicing pairs, on both the reference (`--nopf`)
and our decoder. For `1 1` the periodicity at P was 0.93 to 1.00 on both,
and at P/2 and P/3 it was between −0.29 and 0.17. For `0 0` the
periodicity at P was at most 0.42 (reference) and 0.06 (ours). Every pitch
was classified as expected, and the reference's mixed pairs were never
periodic.

**Result.**

| v0 v1 | `ref_periodic` |
|---|---|
| 0 0 | 0 |
| 0 1 | 0 |
| 1 0 | 0 |
| 1 1 | 1 |

`0 0` is not periodic and `1 1` is, as expected. The two mixed pairs are
both **not periodic** over the tail. They are not the same, though:

- `1 0` gave output identical, sample for sample, to `0 0`. With the
  second bit clear, setting the first bit changed nothing in this steady
  state.
- `0 1` differs from `0 0` but is only weakly periodic (0.341). With the
  first bit clear, setting the second bit did not give a half-voiced
  signal either.

Only both bits set gives voiced output. Why the reference treats the
mixed pairs this way is not settled by this sweep; it is recorded here
for the pitch and voicing work that follows.

`tests/field_tables.rs`'s `voicing_flags_match_reference` checks that the
table says `0 0` is not periodic and `1 1` is, and that our own decoder
(`Codec2::decode` on the same 50 frames, last 25 measured) agrees by the
same `has_clear_period` test. It does.

**Code change.** None in the decoder. The voicing test itself changed,
as described above.

## Pitch

**What was measured.** For each of the 128 pitch indices, the base frame
with that index (both halves voiced) was repeated 50 times and decoded two
ways: by the reference with the post filter off, and by our own
`Codec2::decode`. The period of each steady tail, in samples, is the
table entry.

**Command.**

```sh
cd tools
cargo run --bin sweep-fields -- .. pitch
```

This writes `docs/measurements/tables/pitch.tsv` (columns `index`,
`ref_period`, `ours_period`, three decimals) and prints on standard error
the indices with no clear period and the smallest step between
neighbouring indices.

**Finding the fundamental.** The voicing section showed that
`steady_period`'s autocorrelation peak often lands on a multiple of the
period: 71.10 samples for a period of 35.56. Used raw, the table would
jump between multiples. So the sweep uses a new helper,
`metrics::fundamental_period`, in two steps:

1. **Find the strongest repeat.** It computes the autocorrelation (mean
   removed) and searches it from the first lag where it drops to zero or
   below, up to 400 samples. The highest point is refined with a
   parabola through it and its two neighbours. This peak may sit at P,
   2P, 3P or 4P.
2. **Divide it down.** It tries peak / k for k from large to small and
   keeps the first (the shortest) candidate at which the signal repeats
   with periodicity at least 0.5. That is the same level at which
   `has_clear_period` decides a signal is pitched higher than expected,
   so a fraction of the true period (P/2, P/3) is never chosen. Dividing
   the refined peak keeps its precision: a tenth of a sample at 4P is a
   fortieth of a sample per period.

The candidates never go below the first zero lag. With the mean removed,
the autocorrelation averages zero over one period, so it must reach zero
somewhere inside the first period; no true period is shorter than that
lag. Nothing in this uses our own `decode_wo`: the reference's period is
found from its output alone.

**The ends of the range.** The pitch range runs from about 20 to 160
samples, and `steady_period` searches exactly 20 to 160, so a period at
either edge would come back unrefined or wrong. `fundamental_period`
instead starts at the first zero lag (a few samples) and searches up to
400, so both ends are well inside its range: index 0 measures 159.975
and index 127 measures 20.122. A peak at 400 itself returns no value,
rather than a wrong one. The tests in `tests/metrics.rs` check periods
of 16, 19.5, 20, 160, 170.3 and 200 samples.

**When there is no value.** A row is `nan` when `fundamental_period`
finds nothing or `has_clear_period` is false at the period it found.
No row is `nan`, for the reference or for our decoder.

**Monotonic check.** The tool checks that the reference's periods move
strictly one way with the index over the rows that have a value, and
exits 1 if not. They fall strictly from 159.975 at index 0 to 20.122 at
index 127.

**The smallest neighbour step.** The smallest relative step between
neighbouring indices is 0.623%, between indices 124 and 125, as the tool
prints it from its unrounded periods. Because that is under 1%, the
test's tolerance is a quarter of it, 0.156%, instead of 0.5%. (The test
recomputes the step from the table's three-decimal periods, which moves
both figures slightly.) A rule that is off by even a fraction of a step then
fails: dividing by 127 levels instead of 128 misses by 0.186% at index 5
and the test fails, which was checked by changing `decode_wo` and
changing it back.

**The rule that fits.** The reference's table is uniform in Wo, the
angular frequency 2π / period:

Wo(index) = Wo_min + (index / 128) × (Wo_max − Wo_min), with
Wo_min = 2π / 160 and Wo_max = 2π / 20.

This is the rule `quant::decode_wo` already uses. Fitted against the 128
measured periods, the residuals are:

| rule | largest error | RMS error |
|---|---|---|
| uniform in Wo, steps of 1/128 (ours) | 0.095% (index 116) | 0.036% |
| uniform in Wo, steps of 1/127 | 0.77% | 0.57% |
| uniform in log Wo, same end points | 66% | |
| uniform in period, same end points | 152% | |

The largest error, at index 116, is in the measurement rather than the
rule: our decoder's output, built from exactly that Wo, measures 21.810
there against the reference's 21.808. Over all 128 rows, the two
decoders' measured periods differ by at most 0.085% (index 100).

`tests/field_tables.rs`'s `pitch_table_matches_reference` checks
`2π / decode_wo(index)` against every row with a value, within a quarter
of the smallest neighbour step (computed from the table itself).

**Code change.** None in the decoder. `decode_wo` and `encode_wo` were
already right. The measurement gained `metrics::fundamental_period`.

## Spectrum

The last 50 bits of a frame are ten 5-bit spectrum fields. Together they
give the ten line spectral frequencies (LSFs): ten frequencies, rising
from low to high, that describe the shape of the spectrum, the way the
peaks of a vowel do. The fields are *differential*: field 0 gives the
first frequency, and each later field *n* gives the step up from
frequency *n* − 1 to frequency *n*. So changing field *n* moves frequency
*n* and every frequency above it by the same amount.

The reference's frequencies cannot be printed, so they are measured from
its output. Our decoder's output is measured the same way, and the two
are compared.

### Method

**Measuring the ten frequencies.** `metrics::measured_lsps_hz` (in
`tests/common/metrics.rs`, shared by both packages) fits a 10th-order
all-pole filter to the steady tail: it Hann-windows all 4,000 samples,
takes the autocorrelation up to lag 10 in `f64`, runs the
Levinson-Durbin recursion, and turns the filter into ten frequencies with
the crate's `lpc::lpc_to_lsp`. It does not use the crate's
`lpc::analyze_lpc`, because that one widens every peak slightly
(bandwidth expansion), which would move a known filter's frequencies.
Both `lpc_to_lsp` and `lsp_to_lpc` are already public, so nothing in the
crate changed.

**Resolution on a known filter.** `tests/metrics.rs`'s
`measured_lsps_recover_a_known_filter` builds three known sets of ten
frequencies (spacings from 150 to 400 Hz), turns each into a filter with
`lpc::lsp_to_lpc`, drives it with pulses every 160 samples (50 Hz), and
measures the last 4,000 samples. The worst error over the 30 values is
**0.40 Hz**. That figure holds only for a pure all-pole source: a pulse
train through an all-pole filter is exactly what the fit assumes. The
decoders' output is not that kind of signal (the harmonic comparison
below shows how the reference's departs from it), so the figure does not
carry over to decoded frames. What limits this section is the decoders,
as shown below.

**The frames.** Every row decodes a frame with voicing `1 1`, pitch index
0 (a period of 160 samples, so 79 harmonics below 4 kHz, the most the
pitch field allows), energy index 16, and the spectrum fields at the
**baseline** `9 9 9 9 9 9 9 9 9 9`, except the field being swept. In our
tables index 9 is 250 Hz (300 Hz in the wide tables of fields 3 to 5),
so the baseline frequencies are 250, 500, 750, 1050, 1350, 1650, 1900,
2150, 2400 and 2650 Hz. With these, every one of the 32 values of every
field keeps the ten frequencies in order and below 4 kHz in our tables,
so no row is `nan`. The frame is built by `sweep::lsp_frame`; the
baseline is the constant `sweep::LSP_BASELINE` and is also written in
every row of the table, so the root test rebuilds each frame from the
table alone.

**Command.**

```sh
cd tools
cargo run --bin sweep-fields -- .. lsp
```

This writes `docs/measurements/tables/lsp.tsv`, 320 rows, with columns:

| column | meaning |
|---|---|
| `field`, `index` | the field swept and its value |
| `ref_hz` | the reference's measured frequency number `field` |
| `ours_hz` | the same for our decoder (a record only; the test decodes live) |
| `code_hz` | what `CodebookProfile::analytical().decode_lsps` gives for it |
| `ref_step_hz` | `ref_hz` of the next index minus this one (`nan` on index 31) |
| `baseline` | the ten baseline indices |

It also prints each field's reference steps on standard error.

### The field layout is right

Before looking at sizes, a throwaway probe (not committed) flipped each
of the 50 spectrum bits of the baseline frame one at a time and measured
all ten frequencies on both decoders. On both, flipping a bit of field
*n* moved frequency *n* and the ones above it, and the most significant
bit of every field moved them by about +300 Hz (about +650 Hz in fields
3 to 5, the wide tables). For example, field 0's top bit moved the
reference's frequencies by 243 to 363 Hz (median 330) and ours by 309
to 325 Hz; in our table that bit takes the index from 9 to 22, which is
+325 Hz. So the reference reads the spectrum fields in the same order,
with the same bit widths and the same Gray coding as this crate, and it
too has wider steps in fields 3 to 5.

### Step size per field

The steps are grouped by the step our table takes over the same pair of
indices: 25 Hz everywhere, except fields 3 to 5, which take 25 Hz from
index 0 to 7 and 50 Hz from 7 to 31. The table gives the median measured
step in each group.

| field | code step | reference median | ours median | test |
|---|---|---|---|---|
| 0 | 25 | 25.27 | 23.68 | consistent |
| 1 | 25 | 23.65 | 23.82 | consistent |
| 2 | 25 | 22.78 | 23.49 | consistent |
| 3 | 25 | 17.94 | 22.87 | undecided |
| 3 | 50 | 57.02 | 47.95 | undecided |
| 4 | 25 | 20.60 | 23.05 | undecided (with the rest of field 4) |
| 4 | 50 | 55.12 | 47.11 | undecided |
| 5 | 25 | 24.30 | 22.34 | consistent |
| 5 | 50 | 54.98 | 49.56 | undecided: two clusters |
| 6 | 25 | 23.79 | 23.72 | consistent |
| 7 | 25 | 20.67 | 24.24 | undecided: reads short |
| 8 | 25 | 22.24 | 24.10 | consistent |
| 9 | 25 | 18.74 | 24.35 | undecided: reads short |

Our own decoder measures about 5% under its code steps (23.5 for 25,
47 to 50 for 50): the fit reads a step slightly short. That is the
measurement's bias on a decoder whose true steps are known.

**The reference's measurement is distorted for every field** (see the
next section), so a median within 5 Hz of the code's step means the step
is *consistent with* ours, not confirmed. `tests/field_tables.rs`'s
`lsp_steps_consistent_with_reference` checks that for fields 0, 1, 2, 6
and 8 and field 5's 25 Hz group. It passes.

The rest are in `lsp_steps_undecided_fields`, which is ignored:

- **Fields 3, 4 and 9** miss by more than 5 Hz. For field 3's lower group
  the raw reference step is 17.9 Hz but the median shift of frequencies 3
  to 9 against the baseline row gives 28.4 Hz, on opposite sides of 25.
  The 50 Hz groups of fields 3 and 4 read 52 to 57 Hz depending on the
  method. Field 9 rests on frequency 9 alone, which the reference reads
  short.
- **Field 5's 50 Hz group** has a median of 54.98 Hz, within 5 Hz by
  0.02 Hz, but the steps behind it form two clusters: 36 to 45 Hz from
  index 7 to 16 (one step of 52 at index 15), and 52 to 80 Hz from 17 to
  30. A median over two such clusters says nothing about either.
- **Field 7**'s median of 20.67 Hz is within 5 Hz, but from index 11 to 21
  its steps fall to 9 to 18 Hz (24 Hz at 15 and 20), the same short
  reading as field 9. The median passes only because the steps near the
  baseline are closer to 25.

### Why the values cannot be checked with this measurement

`lsp_tables_match_reference_field_0` to `_9` decode every row with our
decoder and compare its measured frequency with the reference's, within
12.5 Hz (half our smallest step). All ten are ignored. They fail on 222
of the 320 rows, and on every field:

| field | rows off by more than 12.5 Hz | largest difference |
|---|---|---|
| 0 | 32 | 78 Hz |
| 1 | 16 | 23 Hz |
| 2 | 22 | 43 Hz |
| 3 | 29 | 129 Hz |
| 4 | 24 | 171 Hz |
| 5 | 19 | 130 Hz |
| 6 | 6 | 25 Hz |
| 7 | 21 | 111 Hz |
| 8 | 26 | 54 Hz |
| 9 | 27 | 177 Hz |

The brief assumed that whatever bias the measurement has is the same on
both sides. It is not, because the reference's output differs from ours
in ways that have nothing to do with the spectrum fields. The ten
frequencies come from a single 10th-order fit over the whole spectrum, so
a difference anywhere in the spectrum moves every measured frequency a
little, including ones the swept field cannot touch. Flipping field 4's
top bit, for example, moved the reference's measured frequency 1 by
−34 Hz and frequency 3 by −85 Hz (ours: −5 and −24 Hz), though neither
depends on field 4. That is crosstalk through the fit, not a table
difference.

**What the difference is.** A throwaway probe (not committed) took the
DFT of both steady tails at each of the 79 harmonics (Hann window, 4,000
samples, amplitudes in sample units) and compared them, harmonic by
harmonic, in dB. On the baseline frame:

1. **A step near 1 kHz.** Harmonics 2 to 20 (100 to 1,000 Hz) are
   +1.6 to +1.9 dB louder in the reference. From harmonic 21 (1,050 Hz) the
   difference falls to −1.4 dB at 1,050 to 1,200 Hz, eases to about −1.0 to
   −0.7 dB from 1,300 to 1,700 Hz, and reaches about 0 dB by 1,850 Hz.
   So there is a step of about 3 dB between 1,000 and 1,050 Hz, which is
   where the baseline's frequency 3 sits (1,050 Hz). A tilt there is
   enough to pull the fitted frequency 3 down: the reference measures it
   at 959 Hz and ours at 1,026.
2. **Every fifth harmonic is louder.** Harmonics at multiples of 250 Hz
   (250, 500, 750, … 2,500 Hz) are 1.3 to 1.5 dB above their neighbours
   in the reference.
3. **The first harmonic is nearly gone.** At 50 Hz the reference is
   −26.8 dB against ours.
4. **Weak harmonics are removed.** From 2,700 Hz up (where ours is 39 dB
   or more below its strongest harmonic, at amplitude 4.3 and less) the
   reference's harmonics are at the DFT's floor (about 0.3 to 0.6).

Over all 320 rows, counting a harmonic as removed when the reference's
amplitude is under 1.0 and ours is not: every row but one loses some.
The strongest removed harmonic in a row is between 21 and 77 dB below
that row's peak, and has an amplitude in ours of 1.1 to 6.5. So the cut
is not at one level: in 63 rows a harmonic that the reference keeps is
weaker, in ours, than one it removes. The step near 1 kHz also changes
from row to row: averaged over harmonics 2 to 20, the difference ranges
from −2.1 to +2.0 dB, and over harmonics 21 to 40 from −9.0 to 0.0 dB.

**`--nopf` changes nothing here.** For six rows (fields 0, 3, 4, 6 and 9
at various indices) at energy 0, 8, 16, 24 and 31, `c2dec` gave
byte-identical output with and without `--nopf`: 30 of 30. So none of
these effects is the post filter.

**The harmonics agree at the true index.** Take the baseline row's
per-harmonic difference and subtract it from every row as a correction.
It only approximates each row's own difference, which varies by row (the
section above shows the step near 1 kHz moving from row to row). Then,
for each row, compare
the reference's harmonics with ours at the same index, leaving out the
first harmonic and every harmonic under amplitude 1.0 on either side or
in the baseline row. The RMS difference left over is:

| RMS left over | rows |
|---|---|
| 0.5 dB or less | 85 |
| 1 dB or less | 177 |
| 2 dB or less | 286 |
| worst | 5.14 dB (field 0, index 1) |

The median is 0.92 dB. It is small near the baseline and grows steadily
away from it (field 0: 0.19 dB at index 10, 1.81 dB at index 29), and is
largest at the lowest indices of fields 0 to 2 (2 to 5 dB at indices 0
to 3).

Comparing each row with ours at nearby indices (up to 3 either way), the
best match is the same index up to index 12 to 20, depending on the field
(a few low indices match one lower). Above that it drifts to one index
higher in every field, two in fields 0 and 5 to 9 in places, and three in
fields 7 to 9 near the top. Those matches are better than the true index
by only 0.0 to 0.7 dB. (At indices 29 to 31 the search runs out of
higher indices, so the drift reads smaller there.) The cause of the drift
is not known.

So the reference's spectra follow ours from the same bits, apart from
these differences, which vary from row to row, but the LSF fit cannot
see past them. Two other fits were tried and did not remove the
disagreement: fitting only the harmonics within 25 or 30 dB of the
strongest one, and taking the median shift of frequencies *n* to 9
against the field's baseline row. A baseline with 350 Hz spacing made it
worse: every field's reference step then read about 28 Hz.

### Code change

None. The brief allows correcting a field's table from its measured
steps, but no field's measured steps are both outside the 5 Hz test and
consistent between methods, so nothing was changed. Agreement with
`c2enc`'s bits played no part.

### What is still open

- The ten values themselves (each row's absolute frequency) are not
  checked by a test. The harmonic comparison above says the reference
  agrees with ours at the same index within 2 dB on 286 of 320 rows once
  the baseline row's differences are taken out (the differences vary by
  row, so this removes only part of them), but it is not a frequency
  check.
  A real check needs our synthesis to match the reference's (the step
  near 1 kHz, the 250 Hz harmonics, the first harmonic, the removal of
  weak harmonics), or a measurement that does not depend on it.
- The slow drift of the best-matching index above index 12 to 20 is
  unexplained.
- The steps of fields 3, 4, 7 and 9 and of field 5's 50 Hz group are
  undecided.
- What does hold: the field order, bit widths and Gray coding of all ten
  fields; that fields 3 to 5 have a wider upper part; and steps
  consistent with 25 Hz (within 5 Hz, on a distorted measurement) for
  fields 0, 1, 2, 6 and 8 and field 5's lower part.

### The synthesis differences, after phase 2 Task 5

Phase 2's Task 5 measured the four differences listed under [What the
difference is](#why-the-values-cannot-be-checked-with-this-measurement) again and matched our decoder to them; the details
are in `decoder-tuning.md` ("Shaping the spectrum like the reference").
In short:

- **The step near 1 kHz** is real and stays as Task 4's 1.87 dB shelf; with
  the other changes in place it measures about 1.64 dB.
- **Every fifth harmonic louder** is how `c2dec` takes each harmonic's
  amplitude: a sum of the envelope's power over the harmonic's band on a
  512-point grid. At a 50 Hz pitch the bands of harmonics 5, 10, 15, …
  take 4 grid points and the others 3, which is 1.25 dB. Our decoder now
  does the same, and those harmonics agree within 0.15 dB.
- **The first harmonic** stays cut by 29 dB below 150 Hz (Task 4).
- **Weak harmonics** are lowered relative to the rest of the frame by an
  LPC post filter (about 1 to 6 dB for harmonics 10 to 45 dB below the frame's
  mean); the ones "removed" outright sit at about 1 sample unit, an
  absolute level, and copying that removal made speech worse, so it was
  not copied.

With these, the RMS difference between `c2dec`'s steady harmonics and ours
across the 90-row spectrum sweep at pitch index 20 is 0.57 dB (1.02 dB
before), with the committed post filter (0.95/0.90) and the 512-point band
sums. (An earlier figure of 0.55 dB was measured with the first pass's
filter, 0.93/0.87, which was not kept; see `decoder-tuning.md`, Task 5,
Step 2.) A rerun of the field-step comparison above on top of the new
synthesis was not done in Task 5.

### The spectrum tests switched back on, phase 2 Task 6

With Task 5's synthesis in place, Task 6 removed every `#[ignore]` in
`tests/field_tables.rs` and ran it with the tolerances unchanged. Eleven
tests failed: the ten `lsp_tables_match_reference_field_*` tests and
`lsp_steps_undecided_fields`. Each failure is either a wrong table or a
decoder that still shapes the spectrum differently, so each was checked
before deciding.

**The value tests miss on fewer rows.** Task 5 brought the misses from
222 of 320 rows down to 145, but every field still misses somewhere:

| field | rows off by more than 12.5 Hz | largest difference | before Task 5 |
|---|---|---|---|
| 0 | 11 | 51 Hz | 32 |
| 1 | 2 | 19 Hz | 16 |
| 2 | 3 | 25 Hz | 22 |
| 3 | 20 | 130 Hz | 29 |
| 4 | 15 | 119 Hz | 24 |
| 5 | 23 | 101 Hz | 19 |
| 6 | 1 | 12.7 Hz | 6 |
| 7 | 25 | 51 Hz | 21 |
| 8 | 16 | 50 Hz | 26 |
| 9 | 29 | 79 Hz | 27 |

`lsp.tsv` was regenerated (`cargo run --bin sweep-fields -- .. lsp`) so
its `ours_hz` column records the current decoder. Only that column
changed: the reference's columns came out identical, which is expected,
since `c2dec` is deterministic.

**The fit cannot resolve 12.5 Hz on decoded frames.** The plainest way to
see this is to measure our own decoder, whose table values are known
(`code_hz`). The fit puts our decoder's frequency off its own table value
by more than 12.5 Hz on 28 to 31 of the 32 rows of every field, by up to
192 Hz (field 9). On the baseline frame, which is the same bits in every
field's index-9 row, our frequency 9 is fitted at 2,523 Hz against a
table value of 2,650 Hz, and the reference's at 2,595 Hz. So a 72 Hz gap
between the two decoders appears on identical bits; no table can cause
that, since both decoders read the same table index there.

**The harmonics agree at the true index.** A throwaway probe (since
committed: see "The harmonic comparison as a test" below) repeated the
harmonic comparison described above, this time
with no baseline correction: for every row, the DFT of both steady tails
at the 79 harmonics (Hann window, 4,000 samples), the RMS difference in dB
over harmonics 2 to 79 where both amplitudes are at least 1.0, against our
decoder at the same index and at up to 3 indices either way.

| RMS difference at the true index | rows |
|---|---|
| 0.5 dB or less | 145 |
| 1 dB or less | 218 |
| 2 dB or less | 312 |
| worst | 3.67 dB (field 0, index 1) |

The median is 0.57 dB (0.92 dB in phase 1, and that was after the baseline
correction). The best-matching index is the true one on 293 of 320 rows.
The other 27 rows win by 0.13 dB or less:

- fields 0, 1, 2, 6 and 7 at indices 26 to 30: one index higher, by 0.003
  to 0.13 dB;
- field 3 at indices 2 and 6: one lower, by 0.01 dB;
- field 8 at indices 19, 20 and 26 to 30: one or two either way, by up to
  0.09 dB;
- field 9 at indices 24 to 26 and 28: three higher, by up to 0.10 dB.

Phase 1 saw the best match drift steadily to one, two or three indices
higher from index 12 to 20 upward. That drift is gone: what is left is
scattered, small, and in both directions. Fields 4 and 5 have no neighbour
wins at all, and the true index beats its neighbours by a median of 0.65
to 0.68 dB.

How sharp is this check? For each row, the margin is how much worse the
nearest neighbouring index matches than the true one. Its median is 0.2
to 0.7 dB in fields 0 to 8, but only 0.04 dB in field 9: field 9 moves
only the top frequency, where the harmonics are weak, so changing it
barely changes the spectrum. The harmonic check therefore says little
about field 9.

**Verdict: the tables are not shown to be at fault.** On identical bits
the spectra agree to about half a dB and mostly at the true index, while
the 10th-order fit turns those small differences into frequency
differences of tens of Hz. So the value tests' misses do not show a wrong
table; they do not prove the tables right either, since the harmonic check
is a spectrum comparison, not a frequency check, and its one-index wins in
fields 0, 1, 2, 6 and 7 are unexplained. Which harmonics drive it was not isolated; the weak ones the
reference removes and ours only lowers are the likeliest, since the fit
weighs the whole spectrum. Nothing in `src/quant.rs` was changed. The ten
value tests keep an `#[ignore]` whose reason now names this measured cause
and each field's current count.

Ignoring a whole value test costs more in some fields than in others.
Fields 1, 2 and 6 miss on only 2, 3 and 1 of their 32 rows, yet with the
whole test ignored their 30, 29 and 31 passing rows have no regression
protection either: a change that broke them would not fail any test.

**`lsp_steps_undecided_fields`** compares the reference's measured steps
with the table alone; our decoder does not enter it, so Task 5 could not
change it, and it fails exactly as before (fields 3 and 4's 50 Hz groups
read 57.02 and 55.12 Hz, field 3's 25 Hz group 17.94 Hz and field 9 18.74
Hz). The harmonic check speaks against a wrong step in fields 3 to 5: a
true step of 55 Hz instead of 50 would add about 5 Hz per index, two
indices by index 31, and fields 4 and 5 show no drift at all. Field 7
shows only two one-index wins of 0.04 dB or less, at indices 29 and 30.
Field 9 the check cannot decide. The test stays ignored, with a reason
that says so.

### The harmonic comparison as a test

The comparison above is now committed, so it can be re-run and it guards
the tables. The shared code is `tools/src/harmonics.rs`
(`harmonics::lsp_matches`). It prints every row with

```sh
cd tools
cargo run --release --bin harmonic-compare -- lsp
```

and `tools/tests/spectrum_tables.rs` asserts on it (it needs `c2dec`;
`cargo test --release --test spectrum_tables` in `tools/`). The method is
the probe's: Hann window over the 4,000-sample tail, the DFT at each of the
79 harmonics scaled so a sinusoid of amplitude `A` reads `A`, and the RMS
difference in dB over harmonics 2 to 79 where both amplitudes are at least
1.0, against our decoder at the same index and up to three indices either
way. It gives the probe's results: median 0.567 dB, the true index best on
293 of 320 rows, the largest neighbour win 0.133 dB (0.104 in field 9), the
worst row 3.67 dB (field 0, index 1). Two counts differ by one or two rows
(144 rows at 0.5 dB or less against the probe's 145, 216 at 1 dB or less
against 218). Those are rows sitting right at the 0.5 and 1 dB lines; the
probe was not kept, so which detail moved them (most likely its amplitude
scaling against the 1.0 cut-off) cannot be checked.

The test checks fields 0 to 8 (288 rows) and leaves field 9 out, because
the comparison cannot tell field 9's indices apart (a median margin of
0.04 dB, above). Its bounds, and today's values on those 288 rows:

| quantity | today | bound |
|---|---|---|
| largest win of a neighbour over the true index | 0.133 dB | 0.20 dB |
| rows where the true index matches best | 265 of 288 | at least 255 |
| median RMS difference at the true index | 0.62 dB | 0.75 dB |
| worst RMS difference at the true index | 3.67 dB | 4.0 dB |

Each bound leaves headroom over today's value (0.07 dB, 10 rows, 0.13 dB
and 0.33 dB), so that a small decoder change elsewhere does not trip it. This is a new
guard, not a loosened mark: nothing bounded these quantities before. The
neighbour bound is the one aimed at a wrong table entry: an entry off by
one step would make `c2dec`'s row match a neighbour better by roughly that
row's margin today, whose median is 0.20 to 0.69 dB depending on the
field. So 0.20 dB would catch a one-step error in most rows of fields 0 to
5, but in fields 6 to 8, where the margins are smallest, in only about half
of them. It is a spectrum check, not a frequency check, and it does not
replace the ten ignored value tests; whether it meets readiness item 1 is
Rob's call.

**What is still open.** A frequency-level check of the tables still needs
a measurement that does not go through an all-pole fit of the decoded
output, or a synthesis that also matches the reference on the weakest
harmonics. Field 9's steps remain undecided.
