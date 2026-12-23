# How fast the vocoder runs

**Written:** 2026-12-20 23:03 MST
**Last updated:** 2026-12-20 23:56 MST — pure tones, whose pitch rests on rounding, and where the sine and cosine effect was seen

Decode the longest clip in `corpus/tune/`, 15.76 seconds of speech, and
look at the clock. On an Apple M4 Pro the decoder used to need 89
milliseconds. It now needs about 4.6. Every 20 ms frame of sound took 112
microseconds to make and now takes about 6.

Encode the same clip, and the wait has dropped too, from 87 milliseconds to
13, or from 111 microseconds a frame to 17.

This page says how that was measured, what was changed, and how close the
new output is to the old. The decoder comes first, then the encoder.

## The decoder's speed

"× real time" is how many seconds of sound come out per second of work. Old
is commit `acc0eeb`. The two versions were built into one program, which
timed them by turns, five times each, and kept the best time of each. The
load is the number of programs that wanted a processor, averaged over a
minute. This machine has 14 cores, so it was busy, and the ratio between
two times taken by turns means more than either time alone.

| What was decoded | Old | New | Times faster | Load |
|---|---:|---:|---:|---:|
| longest tune clip | 177× | 3,433× | 19.4 | 13 |
| all 10 tune clips | 188× | 3,604× | 19.2 | 13 |
| 5,000 random frames | 127× | 2,871× | 22.6 | 13 |

`tests/speed.rs`, run by turns in both versions while the machine was much
busier (load 30 to 36), gave 114×, 114× and 102× for the old decoder and
2,793×, 2,637× and 1,859× for the new one: 18 to 24 times faster.

## What was changed in the decoder

The decoder builds each 10 ms step of sound by adding up harmonics: cosine
waves at whole multiples of the voice's pitch, up to 79 of them. The step
is 160 samples long, because each one overlaps the next.

The changes were made in this order, and the decoder was timed after each.
The figures are for the longest tune clip and each row includes the rows
above it. Other programs were running, so compare the last column, which is
against the old decoder timed by turns in the same run.

| After this change | Time per frame | Times faster than the old one |
|---|---:|---:|
| nothing yet | 112 µs | 1 |
| 1. the harmonics are turned, not worked out one by one | 18.4 µs (load 20) | 9.6 |
| 2. tables worked out once | 10.7 µs (load 13) | 10.7 |
| 3. a transform made for real numbers | 8.5 µs (load 10) | 13.4 |
| 4. the post filter's cosines are turned too | 5.7 µs (load 8) | 19.7 |

**1. The harmonics.** The old decoder called the cosine function once per
harmonic per sample, up to 25,280 times a frame. But going from one
harmonic to the next only turns the wave's angle by a fixed amount, and
turning takes four multiplications if the cosine and the sine are both
kept. The new decoder does that for many samples side by side, starting
afresh every step.

It also does less of it. A cosine is the same on both sides of its middle
and a sine only changes sign, so starting from the middle of the step gives
two samples for each sum. An unvoiced step (a hiss such as "s") always uses
a 50 Hz spacing, which repeats every 160 samples. Half a repeat later the
even harmonics are the same and the odd ones have changed sign, so keeping
even and odd sums apart gives two samples more, four in all. How much each
of these shortcuts gives was not timed separately.

**2. Tables.** The fade at each end of a step (the Hann window), the
transform's rotation factors and, for unvoiced steps, the tilt (a gentle
cut of the high harmonics) never change, so each is worked out on first use
and kept. A voiced step's pitch varies, so its tilt is still worked out
every time. A test checks each table against its formula. The encoder uses
the same transform, so it got faster too, 1.3 to 1.7 times, and its bits
did not change on any of the 4,163 frames of the 15 clips.

**3. The transform.** The spectrum's shape comes from a 512-point Fourier
transform of 11 real numbers. A transform for complex numbers spends half
its work on imaginary parts that are all 0. The new one packs the real
numbers into a 256-point transform and separates the result afterwards.

**4. The post filter.** For each harmonic the post filter needs the cosines
and sines of 10 multiples of its frequency. These are now turned from one
to the next for all harmonics side by side. The filter gives each phase as
a cosine and a sine, which is what the sum needs, so no angle is worked out
at all. The filter is skipped where its result was never used, in steps at
the lowest energy.

## How close the sound is

The old and new decodes were subtracted sample by sample. The figure is how
far the difference lies below the signal, so larger is closer. The limit
was 40 dB.

| Decoded | Difference below the signal | Largest difference in one sample |
|---|---:|---:|
| 10 tune clips | 74.6 to 85.6 dB | 11 (of 32,767) |
| 5 held-out clips | 80.5 to 86.2 dB | 1 |
| 20,000 random frames | 46.0 dB | 4,186 |

The unit tests in `src/harmonics.rs` also check the harmonic sum against one
done directly in double precision. At 50, 50.4, 101, 200 and 399 Hz its
error is 102 to 128 dB below the signal.

## Random frames

Random frames are what the decoder gets when reception fails. They agree
less well than speech, and the reason decided two details of the code.

The spectrum's shape is `1/|A|²`, where `A` is a sum of 11 terms. In speech
`|A|²` rarely comes near 0. In a random frame the terms can cancel almost
completely, and what is left is mostly rounding error. Dividing by it gives
a loud harmonic whose level and phase depend on how the rounding fell. The
old decoder's own output shows this: with the spectrum's shape worked out
in double precision instead, its decode of the random frames changes by 35
dB below the signal. So 40 dB asks for more agreement with the old decoder
than the old decoder has with exact arithmetic.

- **The rotation factors keep their old rounding error.** The old transform
  stepped each factor from the one before, which leaves them up to about
  5e-6 off. Exact factors brought the decode much closer to the double
  precision one (63 dB on random frames, 86 to 91 dB on speech), but only
  within 35.0 dB of the old decoder on random frames. That misses the
  limit, so the table is filled by the old stepping. Exact factors would
  cost no more: they come from a table either way.
- **A few phases are worked out afresh.** Where `|A|²` is 1e-4 or less
  (`STEPPED_PHASE_MIN`), the post filter works the phase out directly, as
  the old decoder did. Without this, the random frames agreed to 35.6 dB,
  and most of the difference came from two of the 20,000 frames. Doing the
  whole filter in double precision did not help (35.4 dB), because the old
  phase there was rounding error too. Any threshold from 1e-7 to 1e-3 gives
  46.0 dB.
- **Sines and cosines come in pairs.** Asking for the sine and the cosine of
  an angle in one call can give a last digit different from asking for each
  alone, and the compiler chooses which happens. This was seen in arm64
  builds on a Mac and not in x86-64 builds on the same Mac. Moving
  `fill_turns` to another file changed the choice, and 658 of 200,000 random
  frames then decoded differently, by up to 29 of 32,767, as did 24 of the
  clips' 4,163 frames. The function now checks its array bounds before it
  asks, which leaves the pair together, and in release builds the decode is
  exactly the same as before the move.

## The encoder's speed

Old is again commit `acc0eeb`. Commit `4c582b5` is the encoder after the
decoder work above, which had already made it a little faster, because the
two share the transform's table. All three were timed by turns, 8 times
each (5 times for the second table), and the best time of each kept.

The machine was very busy (load 61 on 14 cores), so the ratios say more
than the speeds.

| What was encoded | `acc0eeb` | `4c582b5` | Now | Times faster than `acc0eeb` | Than `4c582b5` |
|---|---:|---:|---:|---:|---:|
| longest tune clip | 181× | 254× | 1,186× | 6.6 | 4.7 |
| all 10 tune clips | 150× | 208× | 1,075× | 7.2 | 5.2 |

The same program built as x86-64 code and run under Rosetta, at the same
load:

| What was encoded | `acc0eeb` | `4c582b5` | Now | Times faster than `acc0eeb` | Than `4c582b5` |
|---|---:|---:|---:|---:|---:|
| longest tune clip | 105× | 188× | 761× | 7.2 | 4.1 |
| all 10 tune clips | 82× | 151× | 642× | 7.8 | 4.3 |

The stack is the memory a function borrows for its working arrays while it
runs. Encoding one frame used to need 40,600 bytes of it and now needs
21,500. The very first frame needs 34,700, because the tables are filled
then; at `4c582b5` it needed 56,400. This was measured by filling the
unused stack with a marker value, encoding a frame, and looking for the
deepest byte that had changed.

## Where the encoder's time went

Before anything was changed, a sampling profiler (macOS `sample`) looked at
the encoder of `4c582b5` once a millisecond for 6 seconds:

| Part | Share |
|---|---:|
| three 2,048-point Fourier transforms | 50% |
| autocorrelation: how well the sound matches itself 18 to 162 samples later | 28% |
| sines and cosines, mostly for the fades at the ends of each window | 5% |
| the coarse pitch search over the 128 pitch levels | 5% |
| turning the LPC filter into LSPs | 4% |
| the LPC filter itself | 2% |
| everything else | 6% |

Now the autocorrelation takes about 16%, the transforms about 30%, and the
coarse pitch search about 13% of a much shorter time.

## What was changed in the encoder

The changes were made in this order. Each figure is for the longest tune
clip, includes the rows above it, and compares with `4c582b5` timed by turns
in the same run, at loads between 30 and 65.

| After this change | Times faster than `4c582b5` |
|---|---:|
| 1. shorter transforms, sums done once, tables | 2.8 |
| 2. the LSP search works on several points at once | 3.2 |
| 3. the autocorrelation adds 16 products at once | 3.6 |
| 4. the transform's last step works on several bins at once | 3.9 |
| 5. the transform's shortest pieces too | 4.7 |

**1. Shorter transforms.** The samples are real numbers, so a transform of
half the length does, as in the decoder. The window is 320 or 400 samples
long and the rest of the 2,048 is zeros, so the first stages of the
transform only make copies; now the copies are written directly. And the
voicing decision for the first half of a frame reads only every fourth bin
of its spectrum. Those bins are exactly what a 512-point transform gives, so
it does that one instead. The spectra keep their 2,048-point resolution.
No two transforms in a frame run over the same samples, so none could be
reused.

**Sums done once.** The autocorrelation compares the sound with itself at
145 distances, and for each it also needs the energy of the two stretches
compared. Those are running totals, so one pass gives them all. In the pitch
search, all 128 candidates add up the same small groups of 3 or 5 bins, so
each group is now added once. The windows and the LSP search's cosines are
tables, filled on first use.

**2. The LSP search.** It looks for the places where two curves cross zero,
on a grid of 257 points, then halves each interval 16 times. The curves are
now worked out at all the grid's points side by side, and the halvings are
done four at a time from the 15 points they could need. Both give exactly
the numbers the old search gave.

**3 to 5. Several numbers at once.** The processor can multiply 4 pairs of
numbers in one instruction, but only if the compiler sees that it may. These
changes rearrange loops so that it does.

A table of which bins each pitch candidate reads was tried as well. It gave
3 to 4% for 12 KB of memory and was left out.

## How close the encoder's bits are

At least 99% of frames had to come out with the same 64 bits. All of them
do:

| Encoded | Frames | Frames that differ from `acc0eeb` |
|---|---:|---:|
| 15 clips | 4,163 | 0 |
| the same clips at 1600 bit/s | 2,079 | 0 |
| noise and clipped tones at five levels | 20,000 | 0 |

The x86-64 build gives the same result. The pass marks' scores
did not move either.

Steady pure tones are the exception. Encode a plain 1000 Hz sine wave, and
340 of 3,264 frames come out with a different pitch, and sometimes different
voicing, than `acc0eeb` gave. The spectrum (the LSPs) and the energy are the
same. It was also seen at 800, 1200, 1500, 1600, 2000, 2400 and 3000 Hz.

The reason is that these tones leave the pitch search nothing to find. The
search squares the samples and looks between 50 and 400 Hz, where a voice
puts a peak at its pitch. A squared tone is a constant plus one tone at
twice the frequency. For the tones above, that wave repeats a whole number
of times in the 400-sample window, so almost nothing spills into the range
being searched: the largest peak there is about 1e-5 of the mean square.
That is rounding noise, and it picks the pitch in the old encoder as much as
in the new one. The two round differently, so they pick differently.

The faster transform also serves the decoder. Its output is the same, sample
for sample, as at `4c582b5` on the 15 clips and on 200,000 random frames.

## How to measure it again

`cargo test --release --test speed -- --nocapture` prints both speeds and
fails if decoding falls below 300 times real time. For a comparison with an
older version, export it with `git archive <commit>` into a new folder and
run the same test in both by turns.

The comparisons of old and new output were made with a scratch program that
isn't in this repository. To build it again:

1. Export the old version with `git archive`, and give its `Cargo.toml` a
   different `version`, so that Cargo can tell the two apart.
2. Make a new package outside the repository that depends on both, each
   under its own name: `old = { package = "astar-codec2", path = "…" }` and
   the same for `new`.
3. Decode every clip's `golden/<set>/<clip>.c2enc.bit` with both, each clip
   with a fresh `Codec2`. For the random frames, fill 20,000 8-byte frames
   from a random number generator with a fixed seed and decode them as one
   stream. Which frames come out matters: a few near-singular ones decide
   the figure, so expect a slightly different one from another generator.
4. For the encoder, encode every clip's `golden/<set>/<clip>.raw` with both
   and count the frames whose 8 bytes differ. The noise and tones were made
   by the program: 100 frames of random samples, then 100 of a clipped sine
   that rises 1 Hz a frame, and so on, with the level stepping through 1,
   0.1, 0.01, 0.001 and 0 every 25 frames.
5. For each decoded stream, add up the squares of the old samples and the
   squares of the differences between old and new. The closeness is ten
   times the base-10 logarithm of the first sum over the second, in dB.
6. For the speeds, time old and new by turns in the same run, five times or
   more, with a fresh `Codec2` each time, and keep the best time of each.
   Note the load (`uptime`) beside them.
