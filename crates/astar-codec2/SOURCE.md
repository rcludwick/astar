# Where this crate came from

`astar-codec2` was written in Rob's separate `astar-m17` repository and copied
into astar on 2026-12-18, from that repository's `main` at commit `9b33455`
("Merge phase 2: the vocoder meets the pass marks"). Only git-tracked files
were copied.

## What was copied

| Path | Why |
|---|---|
| `Cargo.toml`, `src/` | the crate itself (zero dependencies, `std` only) |
| `tests/` | its integration tests |
| `golden/`, `corpus/` | the test data those tests read by relative path: speech clips (`corpus/`, credited in `corpus/CREDITS.md`) and the reference decoder's output for them (`golden/`) |
| `docs/measurements/parameters.md`, `docs/measurements/tables/` | read by `tests/parameters_documented.rs` and `tests/field_tables.rs` |
| `LICENSE`, `LICENSE-EXCEPTIONS.md`, `README.md`, `.gitattributes` | the crate's licence, its App Store permission, its description, and the binary markings for the test data |

## What was left behind

- `tools/`: the measurement programs that wrote `golden/` and the tables.
  They drive the Homebrew `codec2` programs, so they stay in `astar-m17`.
- The rest of `docs/` (the measurement write-ups and the first session's
  archived harness). `parameters.md` links to some of them; they are in
  `astar-m17`.

## What changed in the copy

- `Cargo.toml` takes `version`, `edition`, `rust-version`, `license`,
  `repository` and `authors` from the astar workspace, so the crate follows
  astar's version scheme (`ci/version_manifest.py --check`), and its
  `exclude` list no longer names `tools`.

Nothing in `src/` or `tests/` changed. The copy is now astar's: edit it here.

## Updates from astar-m17

- 2026-12-19: `src/lib.rs`, `src/synth.rs` and `docs/measurements/parameters.md`
  re-copied from `astar-m17` `main` at `f45cf75` ("Hold a floor-energy tone's
  level while its spectrum stays steady"). A steady pure tone used to fade to
  near silence within a second, because it encodes at the floor energy and
  the decoder faded runs of floor-energy frames as garbage. The decoder now
  holds the level while the spectrum stays steady (at least 5 of the 10 LSPs
  within 0.03 rad of the previous frame); garbage still fades. The crate's
  interface is unchanged.
- 2026-12-21: `src/` (with the new `src/fft.rs` and `src/harmonics.rs`),
  `tests/parameters_documented.rs`, `tests/speed.rs`, `README.md` and
  `docs/measurements/parameters.md` re-copied from `astar-m17` `main` at
  `548f7a2` ("Merge the faster vocoder and the small decoder"). Decoding is
  about 19 times faster and encoding about 7 times. Speech encodes to the same
  bits, and the decoded output stays within rounding of the old. The
  interface, the zero dependencies and the ban on `unsafe` are unchanged.
  Tables are filled on first use, so the first frame needs about 34.7 KB of
  stack and later frames about 21.5 KB (it was 40.6 KB). The write-ups that
  the code's comments point to (`speed.md`, `decoder-tuning.md`,
  `field-sweeps.md`) came with it. astar-m17's new `micro/` (a whole-number
  decoder for small radios) was left behind: it is not part of the crate, and
  `tests/parameters_documented.rs` skips its constants when it is missing.
