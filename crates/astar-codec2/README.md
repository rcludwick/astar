# astar-codec2

`astar-codec2` is a speech vocoder written in pure Rust: an independent
implementation, compatible with Codec 2 3200. A vocoder squeezes speech into a
handful of numbers per frame (pitch, loudness, the shape of the spectrum) and
rebuilds audible speech from those numbers on the other end. Codec 2 at
3200 bit/s is the voice mode that M17 digital radio uses, so this crate lets
[`astar`](https://github.com/rcludwick/astar) carry M17 voice without linking
any LGPL code.

The crate has zero dependencies (Rust `std` only) and uses
`#![forbid(unsafe_code)]`.

## What it does

Each frame is 20 ms of audio: 160 samples of 16-bit PCM at 8 kHz. The encoder
turns one frame into 8 bytes (64 bits), and the decoder turns those 8 bytes
back into 160 samples. The 64 bits are split as

| Field | Bits | What it carries |
|---|---|---|
| Voicing | 2 | whether each 10 ms half of the frame is voiced (a hum, like a vowel) or unvoiced (a hiss, like "s") |
| `Wo` | 7 | the pitch, Gray-coded |
| Energy | 5 | how loud the frame is, on a log scale |
| LSP | 50 | the spectral envelope, as ten line spectral pairs quantized one difference at a time |

The encoder estimates pitch and voicing, fits a 10th-order linear-prediction
filter (autocorrelation plus Levinson-Durbin), converts it to line spectral
pairs, and quantizes everything into those fields. The decoder rebuilds the
spectrum and synthesizes harmonics (for voiced sound) or shaped noise (for
unvoiced sound), joining frames by overlap-add.

The code is split into four public modules:

- `lpc`: linear prediction and the conversions between LPC and LSP.
- `quant`: the quantizers for pitch, energy and LSPs, and the
  `CodebookProfile` that holds the LSP tables.
- `bitpack`: packing the quantized fields into 8 bytes and back.
- `synth`: the analyzer (audio to `FrameParams`) and the synthesizer
  (`FrameParams` to audio).

### A small decoder for handheld radios

[`micro/`](micro/) is a separate package: a decoder for the same 3200 bit/s
frames that uses only whole numbers. It is for handheld radios with a small
Cortex-M0+ chip, which has no floating-point unit and little memory. So far it
only decodes, and no radio has run it yet; it has been tested on a Mac and on
an emulated chip.

### 1600 bit/s mode

`MODE_1600` (40 ms frames, 320 samples, still 8 bytes) is also present,
through `Codec2Voice1600` and `CodebookProfile1600`. It is uncalibrated: its
tables have not been measured against the reference decoder.

## Using it

```rust
use astar_codec2::{Codec2, Codec2Mode, Codec2Voice as _, FRAME_SAMPLES};

let mut encoder = Codec2::new(Codec2Mode::Mode3200);
let mut decoder = Codec2::new(Codec2Mode::Mode3200);

let pcm = [0i16; FRAME_SAMPLES];
let bits: [u8; 8] = encoder.encode(&pcm);
let audio: [i16; FRAME_SAMPLES] = decoder.decode(&bits);
```

## Integrating with `~/dev/astar`

The `Codec2Voice` trait has the same shape as
`astar_codec::codec2::Codec2Voice`. Add `astar-codec2` as a path (or git)
dependency in `crates/astar-codec/Cargo.toml` and wrap it:

```rust
use astar_codec2::{Codec2, Codec2Voice as _};

struct IndependentCodec2(Codec2);

impl astar_codec::codec2::Codec2Voice for IndependentCodec2 {
    fn encode(&mut self, pcm: &[i16; 160]) -> [u8; 8] {
        self.0.encode(pcm)
    }

    fn decode(&mut self, bits: &[u8; 8]) -> [i16; 160] {
        self.0.decode(bits)
    }
}
```

## Licensing

Licensed under **AGPL-3.0-only** ([`LICENSE`](LICENSE)) with Rob Ludwick's
AGPLv3 Section 7 **App Store distribution exception**
([`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md)). Zero third-party
dependencies.
