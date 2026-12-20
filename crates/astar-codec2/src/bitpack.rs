// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! MSB-first bit packing and Gray coding for 64-bit Codec 2 `MODE_3200` frames.

use crate::quant::{E_BITS, LPC_ORDER, WO_BITS};

/// Converts a natural binary index to its reflected binary Gray code.
#[must_use]
pub const fn to_gray(val: u32) -> u32 {
    val ^ (val >> 1)
}

/// Converts a reflected binary Gray code back to its natural binary index.
#[must_use]
pub const fn from_gray(mut gray: u32) -> u32 {
    let mut mask = gray >> 1;
    while mask != 0 {
        gray ^= mask;
        mask >>= 1;
    }
    gray
}

/// MSB-first bit writer targeting an 8-byte (64-bit) buffer.
#[derive(Debug)]
pub struct BitWriter {
    buf: [u8; 8],
    bit_pos: usize,
}

impl BitWriter {
    /// Creates an empty 64-bit writer.
    #[must_use]
    pub const fn new() -> Self {
        Self {
            buf: [0u8; 8],
            bit_pos: 0,
        }
    }

    /// Writes the lowest `nbits` of `value`, MSB-first.
    pub fn write(&mut self, value: u32, nbits: u8) {
        let count = usize::from(nbits);
        debug_assert!(self.bit_pos + count <= 64);
        for shift in (0..count).rev() {
            let bit = ((value >> shift) & 1) as u8;
            let byte_idx = self.bit_pos / 8;
            let bit_in_byte = 7 - (self.bit_pos % 8);
            self.buf[byte_idx] |= bit << bit_in_byte;
            self.bit_pos += 1;
        }
    }

    /// Finishes writing and returns the packed 8-byte frame.
    #[must_use]
    pub const fn finish(self) -> [u8; 8] {
        self.buf
    }
}

impl Default for BitWriter {
    fn default() -> Self {
        Self::new()
    }
}

/// MSB-first bit reader over an 8-byte (64-bit) buffer.
#[derive(Debug)]
pub struct BitReader<'a> {
    buf: &'a [u8; 8],
    bit_pos: usize,
}

impl<'a> BitReader<'a> {
    /// Creates a new reader starting at bit 0.
    #[must_use]
    pub const fn new(buf: &'a [u8; 8]) -> Self {
        Self { buf, bit_pos: 0 }
    }

    /// Reads `nbits` bits MSB-first into the lowest bits of a `u32`.
    pub fn read(&mut self, nbits: u8) -> u32 {
        let count = usize::from(nbits);
        debug_assert!(self.bit_pos + count <= 64);
        let mut out = 0u32;
        for _ in 0..count {
            let byte_idx = self.bit_pos / 8;
            let bit_in_byte = 7 - (self.bit_pos % 8);
            let bit = u32::from((self.buf[byte_idx] >> bit_in_byte) & 1);
            out = (out << 1) | bit;
            self.bit_pos += 1;
        }
        out
    }
}

/// Quantized indices for one 64-bit `MODE_3200` frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct QuantizedFrame {
    /// Voicing flags for the two 10 ms subframes (`[subframe0, subframe1]`).
    pub voiced: [bool; 2],
    /// 7-bit fundamental frequency index (`0..128`).
    pub wo_idx: u8,
    /// 5-bit log-energy index (`0..32`).
    pub energy_idx: u8,
    /// 10 differential scalar LSP quantizer indices.
    pub lsp_idx: [u8; LPC_ORDER],
}

/// Packs a [`QuantizedFrame`] into 8 bytes (64 bits) using the `MODE_3200`
/// bit order: `voiced[0]` (1b), `voiced[1]` (1b), Gray-coded `Wo` (7b),
/// Gray-coded `E` (5b), and 10 LSP differential indices totaling 50 bits.
#[must_use]
pub fn pack_3200(frame: &QuantizedFrame, lsp_bits: &[u8; LPC_ORDER], use_gray: bool) -> [u8; 8] {
    let mut w = BitWriter::new();
    w.write(u32::from(frame.voiced[0]), 1);
    w.write(u32::from(frame.voiced[1]), 1);
    let wo = if use_gray {
        to_gray(u32::from(frame.wo_idx))
    } else {
        u32::from(frame.wo_idx)
    };
    let en = if use_gray {
        to_gray(u32::from(frame.energy_idx))
    } else {
        u32::from(frame.energy_idx)
    };
    w.write(wo, WO_BITS);
    w.write(en, E_BITS);
    for i in 0..LPC_ORDER {
        let idx = if use_gray {
            to_gray(u32::from(frame.lsp_idx[i]))
        } else {
            u32::from(frame.lsp_idx[i])
        };
        w.write(idx, lsp_bits[i]);
    }
    w.finish()
}

/// Unpacks 8 bytes (64 bits) into a [`QuantizedFrame`].
#[must_use]
pub fn unpack_3200(bytes: &[u8; 8], lsp_bits: &[u8; LPC_ORDER], use_gray: bool) -> QuantizedFrame {
    let mut r = BitReader::new(bytes);
    let v0 = r.read(1) != 0;
    let v1 = r.read(1) != 0;
    let wo_raw = r.read(WO_BITS);
    let en_raw = r.read(E_BITS);
    let wo_idx = (if use_gray { from_gray(wo_raw) } else { wo_raw }) as u8;
    let energy_idx = (if use_gray { from_gray(en_raw) } else { en_raw }) as u8;
    let mut lsp_idx = [0u8; LPC_ORDER];
    for i in 0..LPC_ORDER {
        let raw = r.read(lsp_bits[i]);
        lsp_idx[i] = (if use_gray { from_gray(raw) } else { raw }) as u8;
    }
    QuantizedFrame {
        voiced: [v0, v1],
        wo_idx,
        energy_idx,
        lsp_idx,
    }
}

/// Quantized indices for one 64-bit `MODE_1600` frame (40 ms = four 10 ms subframes).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct QuantizedFrame1600 {
    /// Voicing flags for the four 10 ms subframes (`[sub0, sub1, sub2, sub3]`).
    pub voiced: [bool; 4],
    /// Two 7-bit fundamental frequency indices (first 20 ms half, second 20 ms half).
    pub wo_idx: [u8; 2],
    /// Two 5-bit log-energy indices (first 20 ms half, second 20 ms half).
    pub energy_idx: [u8; 2],
    /// 10 differential scalar LSP quantizer indices totaling 36 bits.
    pub lsp_idx: [u8; LPC_ORDER],
}

/// Packs a [`QuantizedFrame1600`] into 8 bytes (64 bits) using the `MODE_1600`
/// bit budget: `4b` voicing + `14b` Wo (`2 × 7b`) + `10b` energy (`2 × 5b`)
/// + `36b` LSPs = `64` bits.
#[must_use]
pub fn pack_1600(
    frame: &QuantizedFrame1600,
    lsp_bits: &[u8; LPC_ORDER],
    use_gray: bool,
) -> [u8; 8] {
    let mut w = BitWriter::new();
    for v in frame.voiced {
        w.write(u32::from(v), 1);
    }
    for half in 0..2 {
        let wo = if use_gray {
            to_gray(u32::from(frame.wo_idx[half]))
        } else {
            u32::from(frame.wo_idx[half])
        };
        let en = if use_gray {
            to_gray(u32::from(frame.energy_idx[half]))
        } else {
            u32::from(frame.energy_idx[half])
        };
        w.write(wo, WO_BITS);
        w.write(en, E_BITS);
    }
    for i in 0..LPC_ORDER {
        let idx = if use_gray {
            to_gray(u32::from(frame.lsp_idx[i]))
        } else {
            u32::from(frame.lsp_idx[i])
        };
        w.write(idx, lsp_bits[i]);
    }
    w.finish()
}

/// Unpacks 8 bytes (64 bits) into a [`QuantizedFrame1600`].
#[must_use]
pub fn unpack_1600(
    bytes: &[u8; 8],
    lsp_bits: &[u8; LPC_ORDER],
    use_gray: bool,
) -> QuantizedFrame1600 {
    let mut r = BitReader::new(bytes);
    let voiced = [
        r.read(1) != 0,
        r.read(1) != 0,
        r.read(1) != 0,
        r.read(1) != 0,
    ];
    let mut wo_idx = [0u8; 2];
    let mut energy_idx = [0u8; 2];
    for half in 0..2 {
        let wo_raw = r.read(WO_BITS);
        let en_raw = r.read(E_BITS);
        wo_idx[half] = (if use_gray { from_gray(wo_raw) } else { wo_raw }) as u8;
        energy_idx[half] = (if use_gray { from_gray(en_raw) } else { en_raw }) as u8;
    }
    let mut lsp_idx = [0u8; LPC_ORDER];
    for i in 0..LPC_ORDER {
        let raw = r.read(lsp_bits[i]);
        lsp_idx[i] = (if use_gray { from_gray(raw) } else { raw }) as u8;
    }
    QuantizedFrame1600 {
        voiced,
        wo_idx,
        energy_idx,
        lsp_idx,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gray_code_bijection_and_single_bit_adjacency() {
        for v in 0..256u32 {
            let g = to_gray(v);
            assert_eq!(from_gray(g), v);
            if v > 0 {
                let prev = to_gray(v - 1);
                assert_eq!((g ^ prev).count_ones(), 1);
            }
        }
    }

    #[test]
    fn pack_unpack_3200_round_trip() {
        let lsp_bits = [5u8; LPC_ORDER];
        let q = QuantizedFrame {
            voiced: [true, false],
            wo_idx: 93,
            energy_idx: 19,
            lsp_idx: [1, 14, 31, 0, 22, 17, 8, 29, 4, 11],
        };
        let packed = pack_3200(&q, &lsp_bits, true);
        assert_eq!(unpack_3200(&packed, &lsp_bits, true), q);
        let packed_nat = pack_3200(&q, &lsp_bits, false);
        assert_eq!(unpack_3200(&packed_nat, &lsp_bits, false), q);
    }
}
