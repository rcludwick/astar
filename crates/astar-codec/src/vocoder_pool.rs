// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The vocoder pool: every trusted, attached stick as slots, handed out one
//! pipelined [`AmbeStream`] at a time.
//!
//! - A `DVstick` 30 / `ThumbDV` (AMBE-3000) is one slot, named by its serial.
//! - A `DVstick` 33 (AMBE-3003) enrolled as one (`SERIAL=AMBE3003` in the
//!   [`VocoderTrust`]) is three, `SERIAL#0..#2`: one per channel, and the
//!   channels may run different modes at once — D-Star on #0, YSF on #1.
//!
//! Listing slots opens nothing: they come from the trust list and USB
//! enumeration alone. A slot's port is opened when it is acquired; a 3003 is
//! opened once (its [`Ambe3003`] is held here, owned, not in any global) and
//! its channels are taken from it. Dropping a stream frees its slot. A chip
//! whose port fails frees all three of its slots at once, and the next
//! acquire reopens it with a full handshake.
//!
//! [`crate::ambe::open_ambe_stream`] is the pool's single-vocoder caller: it
//! takes the first free slot of a fresh pool, so D-Star, YSF, NXDN and DMR
//! sessions gain AMBE-3003 support with no change to their API. Bridge mode,
//! which wants several slots at once, is the multi-slot consumer to come.

use std::collections::HashMap;
use std::io;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError, Weak};
use std::thread::JoinHandle;

use ambe_thumbdv::Transport;

use crate::ambe::{
    AmbeStream, ChannelFrame, HwAmbeStream, StreamChip, StreamCounters, StreamStats, VocoderMode,
    open_hw_stream_for_chip, thumbdv_candidate_ports_from, thumbdv_port_override,
};
use crate::ambe3003::{Ambe3003, CHANNELS, ChipPort};
use crate::stick::{AttachedStick, StickChip, StickKind, plan_sticks};
#[cfg(any(doc, test))]
use crate::vocoder_trust::{MODEL_AMBE3000, MODEL_AMBE3003};
use crate::vocoder_trust::{VocoderCandidate, VocoderTrust};

/// A slot's name: the stick's serial, or `SERIAL#n` for channel `n` of an
/// AMBE-3003.
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct SlotId(String);

impl SlotId {
    /// The name as a string.
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl std::fmt::Display for SlotId {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

/// One vocoder slot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VocoderSlot {
    /// Its name.
    pub id: SlotId,
    /// The stick's USB serial.
    pub serial: String,
    /// The port it enumerates as.
    pub port: String,
    /// The AMBE-3003 channel, or `None` for a single-channel stick.
    pub channel: Option<u8>,
    /// The stick's label ([`StickKind::label`]), e.g. [`MODEL_AMBE3000`]
    /// or [`MODEL_AMBE3003`].
    pub model: &'static str,
    /// Which kind of stick it is, for code that orders or groups sticks.
    /// Always a supported kind: a 3000 of either family, or a `DVstick` 33.
    pub kind: StickKind,
}

/// How the pool opens ports: the seam the tests replace.
pub(crate) trait PortOpener: Send + Sync {
    /// An AMBE-3000's port at `baud`, DTR/RTS low.
    fn open_3000(&self, port: &str, baud: u32) -> io::Result<Box<dyn Transport>>;
    /// An AMBE-3003's port at its own baud, no flow control, DTR/RTS low.
    fn open_3003(&self, port: &str) -> io::Result<Box<dyn ChipPort>>;
}

/// The real ports.
struct SerialOpener;

impl PortOpener for SerialOpener {
    fn open_3000(&self, port: &str, baud: u32) -> io::Result<Box<dyn Transport>> {
        Ok(Box::new(ambe_thumbdv::SerialTransport::open(port, baud)?))
    }
    fn open_3003(&self, port: &str) -> io::Result<Box<dyn ChipPort>> {
        crate::ambe3003::open_serial_3003(port)
    }
}

/// A boxed transport as a sized one, for the generic stream opener.
struct BoxedTransport(Box<dyn Transport>);

impl Transport for BoxedTransport {
    fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.0.send(bytes)
    }
    fn recv_some(&mut self, buf: &mut [u8], timeout: std::time::Duration) -> io::Result<usize> {
        self.0.recv_some(buf, timeout)
    }
    fn deassert_control_lines(&mut self) -> io::Result<()> {
        self.0.deassert_control_lines()
    }
}

/// A slot handed out: whose stream holds it, and its counters.
struct Lease {
    generation: u64,
    stats: Arc<StreamStats>,
}

#[derive(Default)]
struct PoolState {
    /// Open AMBE-3003s, by serial.
    chips: HashMap<String, Arc<Ambe3003>>,
    leases: HashMap<SlotId, Lease>,
}

struct PoolInner {
    trust: VocoderTrust,
    candidates: Vec<VocoderCandidate>,
    slots: Vec<VocoderSlot>,
    opener: Arc<dyn PortOpener>,
    state: Mutex<PoolState>,
    /// Held by [`VocoderPool::acquire`] for a whole open, so only one
    /// handshake runs at a time and no two acquires open one chip. `state`
    /// is taken only briefly, never across serial I/O, so a stream's drop,
    /// [`VocoderPool::release`] and [`VocoderPool::counters`] never wait on
    /// a handshake.
    opening: Mutex<()>,
    generation: AtomicU64,
}

impl PoolInner {
    fn state(&self) -> std::sync::MutexGuard<'_, PoolState> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// The trusted vocoders on this machine, as slots. See the module doc.
pub struct VocoderPool {
    inner: Arc<PoolInner>,
}

impl std::fmt::Debug for VocoderPool {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("VocoderPool")
            .field("slots", &self.inner.slots)
            .finish_non_exhaustive()
    }
}

impl VocoderPool {
    /// The pool for `trust`: the attached ports whose USB serial is trusted,
    /// narrowed by `IAX_THUMBDV_PORT` when it is set. **Enumeration only:
    /// nothing is opened.** An empty `trust` enumerates nothing and gives an
    /// empty pool.
    #[must_use]
    pub fn open(trust: &VocoderTrust) -> Self {
        if trust.is_empty() {
            return Self::with_parts(trust, None, Vec::new(), Arc::new(SerialOpener));
        }
        Self::with_parts(
            trust,
            thumbdv_port_override().as_deref(),
            crate::vocoder_trust::list_vocoder_candidates(),
            Arc::new(SerialOpener),
        )
    }

    /// [`VocoderPool::open`] with the pin, the listing and the port opener
    /// injected — the hardware-free seam.
    pub(crate) fn with_parts(
        trust: &VocoderTrust,
        pinned: Option<&str>,
        candidates: Vec<VocoderCandidate>,
        opener: Arc<dyn PortOpener>,
    ) -> Self {
        let attached: Vec<AttachedStick> = if trust.is_empty() {
            Vec::new()
        } else {
            candidates
                .iter()
                .filter(|c| trust.contains(&c.serial))
                .map(|c| AttachedStick {
                    serial: c.serial.trim().to_string(),
                    port: c.port.clone(),
                    kind: StickKind {
                        family: c.family,
                        chip: trust.chip_of(&c.serial),
                    },
                })
                .collect()
        };
        // The stick plan (`crate::stick`): the Automatic order — DVstick 30,
        // xombe 3000, DVstick 33; a xombe 3003 is left out — or only the
        // chosen stick. So every AMBE-3000 comes before any AMBE-3003
        // channel (a DVstick 30 has more headroom per call than a 33's
        // channel), and a chosen stick that is busy is never swapped for
        // another.
        let plan = plan_sticks(&attached, &trust.choice);
        if let Some(notice) = &plan.notice {
            tracing::warn!("{notice}");
        }
        let paths: Vec<String> = plan.sticks.iter().map(|s| s.port.clone()).collect();
        let ports = thumbdv_candidate_ports_from(pinned, &paths);
        let mut slots = Vec::new();
        for st in plan.sticks.into_iter().filter(|s| ports.contains(&s.port)) {
            match st.kind.chip {
                StickChip::Ambe3003 => {
                    for n in 0..CHANNELS {
                        slots.push(VocoderSlot {
                            id: SlotId(format!("{}#{n}", st.serial)),
                            serial: st.serial.clone(),
                            port: st.port.clone(),
                            channel: Some(n),
                            model: st.kind.label(),
                            kind: st.kind,
                        });
                    }
                }
                StickChip::Ambe3000 => slots.push(VocoderSlot {
                    id: SlotId(st.serial.clone()),
                    serial: st.serial.clone(),
                    port: st.port.clone(),
                    channel: None,
                    model: st.kind.label(),
                    kind: st.kind,
                }),
            }
        }
        VocoderPool {
            inner: Arc::new(PoolInner {
                trust: trust.clone(),
                candidates,
                slots,
                opener,
                state: Mutex::default(),
                opening: Mutex::new(()),
                generation: AtomicU64::new(0),
            }),
        }
    }

    /// Every slot, in the order acquire tries them (the stick plan's).
    #[must_use]
    pub fn slots(&self) -> Vec<VocoderSlot> {
        self.inner.slots.clone()
    }

    /// Whether `id` is held by a live stream. A slot on an AMBE-3003 whose
    /// port has failed is free, whatever its old stream is doing.
    #[must_use]
    pub fn is_in_use(&self, id: &SlotId) -> bool {
        let mut state = self.inner.state();
        Self::sweep_dead(&mut state);
        state.leases.contains_key(id)
    }

    /// Forget dead chips, and the leases on their channels.
    fn sweep_dead(state: &mut PoolState) {
        let dead: Vec<String> = state
            .chips
            .iter()
            .filter(|(_, c)| c.is_dead())
            .map(|(s, _)| s.clone())
            .collect();
        for serial in dead {
            tracing::warn!("vocoder {serial}: the AMBE-3003 failed; its three slots are free");
            state.chips.remove(&serial);
            state
                .leases
                .retain(|id, _| crate::ambe3003::split_channel(id.as_str()).0 != serial);
        }
    }

    /// A stream in `mode` on the first free slot that opens, or `None` when
    /// none does. Opening a slot is a bounded serial handshake, so call this
    /// off any UI or audio thread. The stream's slot is freed when it drops.
    #[must_use]
    pub fn acquire(&self, mode: VocoderMode) -> Option<(SlotId, Box<dyn AmbeStream>)> {
        let _opening = self
            .inner
            .opening
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        for slot in &self.inner.slots {
            {
                let mut state = self.inner.state();
                Self::sweep_dead(&mut state);
                if state.leases.contains_key(&slot.id) {
                    continue;
                }
            }
            // Serial I/O from here on, with `state` released.
            let opened = match slot.channel {
                None => self.open_3000(slot, mode),
                Some(n) => self.open_3003_channel(slot, n, mode),
            };
            let Some((stream, worker)) = opened else {
                continue;
            };
            let generation = self.inner.generation.fetch_add(1, Ordering::Relaxed);
            let mut state = self.inner.state();
            state.leases.insert(
                slot.id.clone(),
                Lease {
                    generation,
                    stats: stream.stats(),
                },
            );
            let pooled = PooledStream {
                inner: Some(stream),
                worker: Some(worker),
                pool: Arc::downgrade(&self.inner),
                id: slot.id.clone(),
                generation,
            };
            return Some((slot.id.clone(), Box::new(pooled)));
        }
        None
    }

    fn open_3000(
        &self,
        slot: &VocoderSlot,
        mode: VocoderMode,
    ) -> Option<(HwAmbeStream, JoinHandle<()>)> {
        for baud in ambe_thumbdv::PROBE_BAUDS {
            let Ok(t) = self.inner.opener.open_3000(&slot.port, baud) else {
                continue;
            };
            match open_hw_stream_for_chip(
                BoxedTransport(t),
                mode,
                StreamChip::Ambe3000,
                slot.kind.family.into(),
            ) {
                Ok(s) => return Some(s),
                Err(e) => tracing::debug!("vocoder {}: {} at {baud}: {e}", slot.id, slot.port),
            }
        }
        None
    }

    /// Called with `opening` held and `state` not: only this acquire can be
    /// adding a chip, so the chip it finds missing is not being opened by
    /// anyone else.
    fn open_3003_channel(
        &self,
        slot: &VocoderSlot,
        n: u8,
        mode: VocoderMode,
    ) -> Option<(HwAmbeStream, JoinHandle<()>)> {
        let open_chip = self
            .inner
            .state()
            .chips
            .get(&slot.serial)
            .filter(|c| !c.is_dead())
            .cloned();
        let chip = if let Some(c) = open_chip {
            c
        } else {
            let opener = Arc::clone(&self.inner.opener);
            match Ambe3003::open_trusted_with(
                &self.inner.trust,
                &slot.port,
                &self.inner.candidates,
                |p| opener.open_3003(p),
            ) {
                Ok(c) => {
                    self.inner
                        .state()
                        .chips
                        .insert(slot.serial.clone(), Arc::clone(&c));
                    c
                }
                Err(e) => {
                    tracing::warn!("vocoder {}: {e}", slot.serial);
                    return None;
                }
            }
        };
        let channel = match chip.channel(n) {
            Ok(c) => c,
            Err(e) => {
                tracing::debug!("vocoder {}: {e}", slot.id);
                return None;
            }
        };
        match open_hw_stream_for_chip(
            channel,
            mode,
            StreamChip::Ambe3003Channel,
            slot.kind.family.into(),
        ) {
            Ok(s) => Some(s),
            Err(e) => {
                tracing::warn!("vocoder {}: channel init failed: {e}", slot.id);
                None
            }
        }
    }

    /// Free `id` now, without waiting for its stream to drop. The stream
    /// keeps its port or channel until it is dropped, so an acquire in the
    /// meantime passes that slot over rather than sharing it.
    pub fn release(&self, id: &SlotId) {
        self.inner.state().leases.remove(id);
    }

    /// The counters of the stream holding `id`, if one does.
    #[must_use]
    pub fn counters(&self, id: &SlotId) -> Option<StreamCounters> {
        self.inner
            .state()
            .leases
            .get(id)
            .map(|l| l.stats.snapshot())
    }
}

/// A stream from the pool: frees its slot when dropped, after its worker has
/// let go of the port or channel, so the slot is usable again at once.
struct PooledStream {
    inner: Option<HwAmbeStream>,
    worker: Option<JoinHandle<()>>,
    pool: Weak<PoolInner>,
    id: SlotId,
    generation: u64,
}

impl PooledStream {
    fn s(&self) -> &HwAmbeStream {
        self.inner
            .as_ref()
            .unwrap_or_else(|| unreachable!("taken only in drop"))
    }
    fn s_mut(&mut self) -> &mut HwAmbeStream {
        self.inner
            .as_mut()
            .unwrap_or_else(|| unreachable!("taken only in drop"))
    }
}

impl AmbeStream for PooledStream {
    fn submit_decode(&mut self, frame: ChannelFrame) {
        self.s_mut().submit_decode(frame);
    }
    fn poll_decoded(&mut self) -> Option<[i16; 160]> {
        self.s_mut().poll_decoded()
    }
    fn in_flight(&self) -> usize {
        self.s().in_flight()
    }
    fn submit_encode(&mut self, pcm: [i16; 160]) {
        self.s_mut().submit_encode(pcm);
    }
    fn poll_encoded(&mut self) -> Option<ChannelFrame> {
        self.s_mut().poll_encoded()
    }
    fn in_flight_encoded(&self) -> usize {
        self.s().in_flight_encoded()
    }
    fn max_in_flight(&self) -> usize {
        self.s().max_in_flight()
    }
    fn counters(&self) -> Option<StreamCounters> {
        self.s().counters()
    }
}

impl Drop for PooledStream {
    fn drop(&mut self) {
        // Closing the request channel stops the worker within one idle wait;
        // joining it means the port (or channel) is closed when this returns.
        drop(self.inner.take());
        if let Some(w) = self.worker.take() {
            let _ = w.join();
        }
        if let Some(pool) = self.pool.upgrade() {
            let mut state = pool.state();
            if state
                .leases
                .get(&self.id)
                .is_some_and(|l| l.generation == self.generation)
            {
                state.leases.remove(&self.id);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ambe_sim::{Sim3003, SimTransport};
    use crate::ambe3003::test_ports::Recording;
    use std::sync::atomic::{AtomicBool, AtomicUsize};
    use std::time::{Duration, Instant};

    const STICK30: &str = "/dev/cu.usbserial-TESTSER1";
    const STICK33: &str = "/dev/cu.usbserial-TESTSER3";
    const CAT: &str = "/dev/cu.usbserial-CATCABLE";

    fn candidates() -> Vec<VocoderCandidate> {
        [
            (STICK30, "TESTSER1"),
            (CAT, "CATCABLE"),
            (STICK33, "TESTSER3"),
        ]
        .into_iter()
        .map(|(port, serial)| VocoderCandidate {
            serial: serial.into(),
            port: port.into(),
            product: None,
            vid: 0x0403,
            pid: 0x6015,
            family: crate::stick::StickFamily::Dvsi,
        })
        .collect()
    }

    /// Sims for every open, counted; the 3003s' failure switches kept.
    #[derive(Default)]
    struct Fake {
        opened: Mutex<Vec<String>>,
        opens_3003: AtomicUsize,
        fail: Mutex<Vec<Arc<AtomicBool>>>,
    }

    impl PortOpener for Fake {
        fn open_3000(&self, port: &str, _baud: u32) -> io::Result<Box<dyn Transport>> {
            self.opened.lock().unwrap().push(port.to_string());
            Ok(Box::new(SimTransport::new()))
        }
        fn open_3003(&self, port: &str) -> io::Result<Box<dyn ChipPort>> {
            self.opened.lock().unwrap().push(port.to_string());
            self.opens_3003.fetch_add(1, Ordering::SeqCst);
            let r = Recording::new(Sim3003::new());
            self.fail.lock().unwrap().push(Arc::clone(&r.fail));
            Ok(Box::new(r))
        }
    }

    fn pool(list: &str) -> (VocoderPool, Arc<Fake>) {
        let fake = Arc::new(Fake::default());
        let pool = VocoderPool::with_parts(
            &VocoderTrust::parse_list(list),
            None,
            candidates(),
            Arc::clone(&fake) as Arc<dyn PortOpener>,
        );
        (pool, fake)
    }

    fn ids(pool: &VocoderPool) -> Vec<String> {
        pool.slots().into_iter().map(|s| s.id.0).collect()
    }

    fn pcm(i: usize) -> [i16; 160] {
        let mut f = [0i16; 160];
        for (k, s) in f.iter_mut().enumerate() {
            *s = i16::try_from((i * 37 + k * 11) % 2_000).unwrap() - 1_000;
        }
        f
    }

    fn wait<T>(mut poll: impl FnMut() -> Option<T>) -> T {
        let until = Instant::now() + Duration::from_secs(5);
        loop {
            if let Some(v) = poll() {
                return v;
            }
            assert!(Instant::now() < until, "timed out waiting on the stream");
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    /// Encode `n` frames one at a time, then decode them; the frames and PCM.
    fn round_trip(s: &mut dyn AmbeStream, n: usize) -> (Vec<ChannelFrame>, Vec<[i16; 160]>) {
        let mut frames = Vec::new();
        for i in 0..n {
            s.submit_encode(pcm(i));
            frames.push(wait(|| s.poll_encoded()));
        }
        let mut out = Vec::new();
        for f in &frames {
            s.submit_decode(*f);
            out.push(wait(|| s.poll_decoded()));
        }
        (frames, out)
    }

    #[test]
    fn a_dvstick_30_is_one_slot_and_a_33_is_three() {
        let (p, fake) = pool("TESTSER1,TESTSER3=AMBE3003");
        assert_eq!(
            ids(&p),
            vec!["TESTSER1", "TESTSER3#0", "TESTSER3#1", "TESTSER3#2"]
        );
        let slots = p.slots();
        assert_eq!(slots[0].channel, None);
        assert_eq!(slots[0].model, MODEL_AMBE3000);
        assert_eq!(slots[0].port, STICK30);
        assert_eq!(slots[3].channel, Some(2));
        assert_eq!(slots[3].model, MODEL_AMBE3003);
        assert_eq!(slots[0].kind.chip, StickChip::Ambe3000);
        assert_eq!(slots[3].kind.chip, StickChip::Ambe3003);
        assert_eq!(slots[3].port, STICK33);
        // An untagged 33 is driven as a single-channel stick, and the CAT
        // cable is never a slot.
        let (p2, _) = pool("TESTSER3");
        assert_eq!(ids(&p2), vec!["TESTSER3"]);
        assert!(ids(&pool("CATCABLE=AMBE3003").0).contains(&"CATCABLE#0".to_string()));
        assert_eq!(ids(&pool("").0), Vec::<String>::new());
        assert_eq!(
            fake.opened.lock().unwrap().len(),
            0,
            "listing opens nothing"
        );
    }

    #[test]
    fn a_dvstick_30_comes_before_a_33_whatever_the_enumeration_order() {
        let trust = VocoderTrust::parse_list("TESTSER1,TESTSER3=AMBE3003");
        let fake: Arc<dyn PortOpener> = Arc::new(Fake::default());
        let mut listed = candidates();
        listed.reverse();
        let p = VocoderPool::with_parts(&trust, None, listed, fake);
        let got = ids(&p);
        assert_eq!(got.first().map(String::as_str), Some("TESTSER1"), "{got:?}");
        let channels: Vec<&String> = got.iter().filter(|i| i.starts_with("TESTSER3")).collect();
        assert_eq!(channels, ["TESTSER3#0", "TESTSER3#1", "TESTSER3#2"]);
    }

    /// One stick of each of the four kinds, listed worst first.
    fn four_kinds() -> (VocoderTrust, Vec<VocoderCandidate>) {
        use crate::stick::StickFamily::{Dvsi, Xombe};
        let cands = [
            ("XOMBE33", Xombe),
            ("DV33", Dvsi),
            ("XOMBE30", Xombe),
            ("DV30", Dvsi),
        ]
        .into_iter()
        .map(|(serial, family)| VocoderCandidate {
            serial: serial.into(),
            port: format!("/dev/cu.usbmodem-{serial}"),
            product: None,
            vid: if family == crate::stick::StickFamily::Xombe {
                0x2E8A
            } else {
                0x0403
            },
            pid: if family == crate::stick::StickFamily::Xombe {
                0x0009
            } else {
                0x6015
            },
            family,
        })
        .collect();
        let trust = VocoderTrust::parse_list("XOMBE33,DV33=AMBE3003,XOMBE30,DV30")
            .with_chip("XOMBE33", "AMBE3003");
        (trust, cands)
    }

    #[test]
    fn automatic_orders_dvstick_30_xombe_3000_dvstick_33_and_leaves_out_a_xombe_3003() {
        let (trust, cands) = four_kinds();
        let p = VocoderPool::with_parts(&trust, None, cands, Arc::new(Fake::default()));
        assert_eq!(
            ids(&p),
            vec!["DV30", "XOMBE30", "DV33#0", "DV33#1", "DV33#2"]
        );
        let kinds: Vec<&str> = p.slots().iter().map(|s| s.kind.as_str()).collect();
        assert_eq!(
            kinds,
            [
                "dvsi-3000",
                "xombe-3000",
                "dvsi-3003",
                "dvsi-3003",
                "dvsi-3003"
            ]
        );
    }

    #[test]
    fn a_dvstick_33_is_picked_when_it_is_the_only_supported_stick() {
        let (trust, cands) = four_kinds();
        let trust = VocoderTrust::new(trust.entries().into_iter().filter(|e| e.contains("33")))
            .with_chip("XOMBE33", "AMBE3003");
        let p = VocoderPool::with_parts(&trust, None, cands, Arc::new(Fake::default()));
        assert_eq!(ids(&p), vec!["DV33#0", "DV33#1", "DV33#2"]);
        let (slot, _stream) = p.acquire(VocoderMode::Dstar).expect("a 33 channel");
        assert_eq!(slot.as_str(), "DV33#0");
    }

    #[test]
    fn a_chosen_dvstick_33_narrows_automatic_and_is_never_swapped_when_busy() {
        let (trust, cands) = four_kinds();
        let trust = trust.with_choice(crate::stick::StickChoice::Serial("DV33".into()));
        let p = VocoderPool::with_parts(&trust, None, cands, Arc::new(Fake::default()));
        assert_eq!(ids(&p), vec!["DV33#0", "DV33#1", "DV33#2"]);
        let held: Vec<_> = (0..3)
            .map(|_| p.acquire(VocoderMode::Dstar).expect("a channel"))
            .collect();
        assert!(held.iter().all(|(id, _)| id.as_str().starts_with("DV33#")));
        assert!(
            p.acquire(VocoderMode::Dstar).is_none(),
            "all three channels busy: no DVstick 30 is swapped in"
        );
    }

    #[test]
    fn the_pin_narrows_the_slots_within_the_trusted_list() {
        let trust = VocoderTrust::parse_list("TESTSER1,TESTSER3=AMBE3003");
        let fake: Arc<dyn PortOpener> = Arc::new(Fake::default());
        let p = VocoderPool::with_parts(&trust, Some(STICK33), candidates(), Arc::clone(&fake));
        assert_eq!(ids(&p), vec!["TESTSER3#0", "TESTSER3#1", "TESTSER3#2"]);
        let p = VocoderPool::with_parts(&trust, Some(CAT), candidates(), fake);
        assert_eq!(
            ids(&p),
            Vec::<String>::new(),
            "a pin at an untrusted port gives nothing"
        );
    }

    #[test]
    fn the_real_pool_with_empty_trust_is_empty() {
        let p = VocoderPool::open(&VocoderTrust::none());
        assert_eq!(p.slots().len(), 0);
        assert!(p.acquire(VocoderMode::Dstar).is_none());
    }

    #[test]
    fn channels_of_one_port_share_its_chip_and_a_dead_one_reopens() {
        let (p, fake) = pool("TESTSER3=AMBE3003");
        let (id0, sa) = p.acquire(VocoderMode::Dstar).unwrap();
        let (id1, sb) = p.acquire(VocoderMode::Dstar).unwrap();
        let (id2, sc) = p.acquire(VocoderMode::Dstar).unwrap();
        assert_eq!(
            [id0.as_str(), id1.as_str(), id2.as_str()],
            ["TESTSER3#0", "TESTSER3#1", "TESTSER3#2"]
        );
        assert_eq!(
            fake.opens_3003.load(Ordering::SeqCst),
            1,
            "one open for three"
        );
        assert!(p.acquire(VocoderMode::Dstar).is_none(), "all three taken");
        // The port fails: all three slots are free at once.
        fake.fail.lock().unwrap()[0].store(true, Ordering::Release);
        let until = Instant::now() + Duration::from_secs(2);
        while [&id0, &id1, &id2].iter().any(|id| p.is_in_use(id)) {
            assert!(Instant::now() < until, "a dead chip frees its slots");
            std::thread::sleep(Duration::from_millis(1));
        }
        // The next acquire is a full reopen, while the old streams still exist.
        let (again, mut s) = p.acquire(VocoderMode::Dstar).unwrap();
        assert_eq!(again, id0);
        assert_eq!(fake.opens_3003.load(Ordering::SeqCst), 2);
        let (_, out) = round_trip(s.as_mut(), 3);
        assert_eq!(out, vec![pcm(0), pcm(1), pcm(2)]);
        drop((sa, sb, sc));
    }

    #[test]
    fn mixed_modes_run_on_one_chip_at_once() {
        let (p, _fake) = pool("TESTSER3=AMBE3003");
        let modes = [VocoderMode::Dstar, VocoderMode::YsfDn, VocoderMode::Dmr];
        let streams: Vec<_> = modes.iter().map(|&m| p.acquire(m).unwrap()).collect();
        let handles: Vec<_> = streams
            .into_iter()
            .zip(modes)
            .map(|((id, mut s), mode)| {
                std::thread::spawn(move || {
                    let (frames, out) = round_trip(s.as_mut(), 20);
                    assert!(frames.iter().all(|f| f.mode() == mode), "{id}: {mode:?}");
                    assert_eq!(out, (0..20).map(pcm).collect::<Vec<_>>(), "{id}");
                    assert_eq!(s.max_in_flight(), 1);
                    id
                })
            })
            .collect();
        let ids: Vec<_> = handles.into_iter().map(|h| h.join().unwrap()).collect();
        assert_eq!(ids.len(), 3);
    }

    #[test]
    fn a_30_takes_the_first_slot_with_the_3000_pacing() {
        let (p, fake) = pool("TESTSER1,TESTSER3=AMBE3003");
        let (id, mut s) = p.acquire(VocoderMode::Dstar).unwrap();
        assert_eq!(id.as_str(), "TESTSER1");
        assert_eq!(s.max_in_flight(), crate::ambe::AMBE_STREAM_MAX_IN_FLIGHT);
        let (_, out) = round_trip(s.as_mut(), 4);
        assert_eq!(out.len(), 4);
        let c = p.counters(&id).unwrap();
        assert_eq!((c.encoded, c.decoded), (4, 4));
        assert_eq!(fake.opened.lock().unwrap().as_slice(), [STICK30]);
        // The next is the 33's first channel.
        let (id2, _s2) = p.acquire(VocoderMode::YsfDn).unwrap();
        assert_eq!(id2.as_str(), "TESTSER3#0");
    }

    #[test]
    fn dropping_a_stream_frees_its_slot_and_release_forgets_the_lease() {
        let (p, _fake) = pool("TESTSER3=AMBE3003");
        let (a, sa) = p.acquire(VocoderMode::Dstar).unwrap();
        assert!(p.is_in_use(&a));
        drop(sa);
        assert!(!p.is_in_use(&a));
        let (again, sa) = p.acquire(VocoderMode::Dstar).unwrap();
        assert_eq!(again, a, "the freed channel is taken first");
        p.release(&a);
        assert!(!p.is_in_use(&a));
        // Its stream still holds channel 0, so the next acquire passes it by.
        let (next, _sb) = p.acquire(VocoderMode::Dstar).unwrap();
        assert_eq!(next.as_str(), "TESTSER3#1");
        drop(sa);
    }
}
