// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Audio device router: owns cpal streams and hands each call its channel ends.
//!
//! Phase 1 (iax-42e9): a trivial 1-mic / 1-output form. The call runtime is
//! already channel-based — it consumes `tx_frames` (20 ms PCM TX frames)
//! and emits to `rx_frames` (PCM RX frames). Codec transcode happens at the
//! network edge (iax-31f7), not in the audio layer. The router owns the streams
//! so `Client::dial` no longer does. Phase 2 grows this to N lanes/buses.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex};

use astar_record::tap::{PcmChunk, Tap, TapSlot};

use crate::meter::peak;
use crate::mixer::{Mixer, RxFrame, RxJitterConfig, RxJitterSettings};
use crate::monitor_out::{MONITOR_TAP_CAPACITY, MonitorOutput};
use crate::spectrum::SpectrumAnalyzer;
use crate::{
    AudioBackend, AudioError, Compressor, CompressorParams, DenoiseChain, DenoiseMode,
    DenoiseStatus, DeviceInfo, Direction, InputSink, MicProfile, NoiseReducer, OutputSource,
    RNNOISE_RATE, RnnoiseStage, StreamConfig, StreamHandle,
};

/// Identifies a capture device within the router (mics are 1:1, never shared).
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct MicId(String);
impl MicId {
    #[must_use]
    pub fn new(s: impl Into<String>) -> Self {
        Self(s.into())
    }
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// Identifies a playback device within the router (outputs may be shared/summed).
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct OutputId(String);
impl OutputId {
    #[must_use]
    pub fn new(s: impl Into<String>) -> Self {
        Self(s.into())
    }
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// The two channel ends a call runtime needs. The router keeps the other ends.
pub struct CallAudio {
    /// 20 ms PCM TX frames the run-loop encodes and pumps onto the wire.
    pub tx_frames: Receiver<Vec<i16>>,
    /// Decoded PCM RX frames the run-loop forwards from `VoiceReceived`.
    ///
    /// An [`RxFrame`] carrying an [`crate::RxClock`] is played out of the
    /// lane's adaptive jitter buffer; bare PCM (`RxFrame::from(pcm)`) goes
    /// straight through, as it always did (iax-rxjb).
    pub rx_frames: Sender<RxFrame>,
    /// VOX pre-roll lead signal (iax-2733): the mic lane stores the number of
    /// look-back frames it just flushed AHEAD of the live stream on each
    /// gate-up edge; the run-loop reads-and-clears it to keep its media-clock
    /// ladder from mistaking the deliberate lead for >80 ms drift. Always `0`
    /// when pre-roll is disabled (`preroll_ms == 0`), so the ladder path is
    /// byte-identical to today in that case. Shared with the lane (audio
    /// thread) and the run-loop (call thread).
    pub preroll_lead: Arc<AtomicU32>,
}

/// One open capture device: its stream handle plus the live control cells the
/// lane runs on (swappable destination, PTT gate, TX peak). Phase 2 static
/// wiring; Phase 3's `route()` swaps `dest`.
struct MicSlot {
    /// Kept alive so the cpal input stream stays open; read by
    /// [`AudioRouter::close_mic`] when the lane is torn down.
    handle: Box<dyn StreamHandle>,
    /// The device's name, for saying which mic stopped.
    name: String,
    dest: MicDest,
    gate: Arc<AtomicBool>,
    /// Capture-gain cell (f32 bits, default 1.0) shared with the lane.
    gain: Arc<AtomicU32>,
    /// Noise-reduction toggle shared with the lane.
    denoise: Arc<AtomicBool>,
    /// Compressor toggle shared with the lane.
    compress: Arc<AtomicBool>,
    /// Compressor strength cell (f32 bits, 0.0..=1.0) shared with the lane.
    compress_level: Arc<AtomicU32>,
    /// TX trim cell (f32 bits, 0.0..=4.0, default 1.0 = unity) shared with the
    /// lane: the always-on final gain stage after the compressor (iax-750a).
    tx_trim: Arc<AtomicU32>,
    /// Calibrated per-mic profile cell; the lane rebuilds its NR on `profile_gen` bump.
    profile: Arc<Mutex<Option<MicProfile>>>,
    /// Generation counter the lane watches to rebuild NR from `profile` on the audio thread.
    profile_gen: Arc<AtomicU32>,
    /// Shared TX peak cell (f32 bits) for per-lane metering.
    tx_peak: Arc<AtomicU32>,
    /// Shared live TX spectrum analyzer (iax-2b09): the lane feeds it the
    /// post-DSP, pre-encode TX PCM so a harness can draw the outgoing-audio
    /// spectrum during a call.
    tx_spectrum: Arc<Mutex<SpectrumAnalyzer>>,
    /// Shared mic INPUT peak cell (f32 bits): post-gain, pre-NoiseReducer, and
    /// metered CONTINUOUSLY — even while unkeyed — so a consumer's VOX can key
    /// from silence (iax-5c30).
    mic_input_peak: Arc<AtomicU32>,
    /// Shared VOX loudness cell (f32 bits): the mean power of the same
    /// post-gain, pre-denoise input over the last 50 ms ([`crate::VoxLevel`]).
    /// Same tap as `mic_input_peak`; this is what VOX keys from, so a single
    /// click cannot.
    mic_vox_power: Arc<AtomicU32>,
    /// VOX pre-roll length in ms (iax-2733): how much look-back audio the lane
    /// flushes ahead of the live stream on key-up. `0` = disabled (the lane
    /// keeps today's cheap unkeyed early-return; no ring, no unkeyed DSP).
    /// Clamped to `0..=MAX_PREROLL_MS` by the control side.
    preroll_ms: Arc<AtomicU32>,
    /// Cumulative cpal capture overruns on this mic's input stream (iax-9e55):
    /// dropped input buffers (holes in the captured PCM), the lead suspect for
    /// choppy TX. Bumped on the capture thread by `CaptureGapWatch`; read via
    /// [`AudioRouter::mic_capture_overruns`]. A plain `u64` health counter.
    overruns: Arc<AtomicU64>,
    /// Which noise-reduction chain the lane is running, packed by
    /// `DenoiseStatus::to_bits` — the read-only capability line.
    denoise_status: Arc<AtomicU64>,
    /// Neural denoise strength (f32 bits, `0.0..=1.0`; `1.0` = full).
    denoise_strength: Arc<AtomicU32>,
    /// Active TX announcement injected ahead of the mic (iax-e30d).
    inject: InjectCell,
    /// The lane's sent-audio recording tap; [`AudioRouter::set_record_taps`]
    /// fills it. Inert on the injected-sink paths, which have no `MicLane`.
    sent: TapSlot<PcmChunk>,
}

impl MicSlot {
    /// Open or shut the PTT gate. An over that begins starts the transmit
    /// spectrum over: with no pre-roll the lane feeds it nothing while
    /// unkeyed, so it still holds the end of the last over. With pre-roll it
    /// was fed all along, and what it holds is how this over begins.
    ///
    /// It happens here, before the gate opens, so that the audio thread has
    /// nothing more to do and no reader sees the old sound in the new over.
    fn set_gate(&self, keyed: bool) {
        let begins = keyed && !self.gate.load(Ordering::Relaxed);
        if begins
            && self.preroll_ms.load(Ordering::Relaxed) < VOICE_FRAME_MS
            && let Ok(mut sa) = self.tx_spectrum.lock()
        {
            sa.forget_sound();
        }
        self.gate.store(keyed, Ordering::Relaxed);
    }
}

/// One open playback device: its stream handle plus the shared `Mixer` the
/// router adds/removes call RX channels to, and the bus RX peak cell.
struct OutSlot {
    /// Kept alive so the cpal output stream stays open; read by
    /// [`AudioRouter::close_output`] when the bus is torn down.
    handle: Box<dyn StreamHandle>,
    /// The device's name, for saying which speaker stopped.
    name: String,
    mixer: Arc<Mutex<Mixer>>,
    /// Shared output-gain cell (f32 bits, default 1.0) for this bus.
    rx_gain: Arc<AtomicU32>,
    /// Shared RX peak cell (f32 bits) for per-bus metering.
    rx_peak: Arc<AtomicU32>,
    /// Shared live RX spectrum analyzer (iax-2b09): the bus feeds it the
    /// post-mix decoded RX PCM so a harness can draw the received-audio
    /// spectrum during a call.
    rx_spectrum: Arc<Mutex<SpectrumAnalyzer>>,
    /// RX/output compression toggle shared with the bus (iax-a4e7 PHASE 1).
    rx_compress: Arc<AtomicBool>,
    /// RX/output compression strength cell (f32 bits, 0.0..=1.0) shared with
    /// the bus.
    rx_compress_level: Arc<AtomicU32>,
    /// The bus's heard-audio tap slots, one per [`HeardConsumer`];
    /// [`AudioRouter::set_heard_tap`] fills them. Inert on the
    /// injected-source path, which has no `OutputBus`.
    heard: HeardSlots,
}

/// Who listens to the heard audio of an output bus. Each consumer has its
/// own tap slot on every bus, so a slow or full one never costs another its
/// audio, and each keeps its own drop and contention counts.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum HeardConsumer {
    /// The recorder: [`AudioRouter::set_record_taps`]'s `heard`.
    Record,
    /// The SSTV picture decoder.
    Sstv,
    /// The speaker monitor: a listen-only copy played on a second device
    /// ([`AudioRouter::set_monitor`]).
    Monitor,
}

impl HeardConsumer {
    /// How many consumers there are (the length of a bus's slot array).
    pub const COUNT: usize = 3;
    /// Every consumer, in slot order.
    pub const ALL: [Self; Self::COUNT] = [Self::Record, Self::Sstv, Self::Monitor];

    const fn index(self) -> usize {
        match self {
            Self::Record => 0,
            Self::Sstv => 1,
            Self::Monitor => 2,
        }
    }
}

/// What the speaker monitor is doing ([`AudioRouter::monitor_state`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MonitorState {
    /// No monitor device is chosen, or none is open because no output bus
    /// is (it opens with the next one).
    Off,
    /// The monitor stream is open and playing the output's audio.
    Playing,
    /// A monitor device is chosen but cannot play: why, in words.
    Unavailable(String),
}

/// What [`AudioRouter::set_monitor`] did.
#[must_use = "drop `closed` outside your locks; check `opened`"]
pub struct MonitorChange {
    /// The monitor stream the change closed, if one was open. Dropping or
    /// stopping it closes the stream, which can stall briefly on `CoreAudio`,
    /// so a caller holding a lock carries it out first.
    pub closed: Option<Box<dyn StreamHandle>>,
    /// `Ok` when the new choice opened, or will open with the next bus, or
    /// was refused as the output's own device (see
    /// [`AudioRouter::monitor_state`]). An error from resolving or opening
    /// the device otherwise.
    pub opened: Result<(), AudioError>,
}

/// Two stream handles closed as one: the last output bus and the speaker
/// monitor that closes with it ([`AudioRouter::close_output`]).
struct HandleBundle {
    main: Box<dyn StreamHandle>,
    extra: Box<dyn StreamHandle>,
}

impl StreamHandle for HandleBundle {
    fn stop(self: Box<Self>) {
        self.main.stop();
        self.extra.stop();
    }
    fn pause(&self) -> Result<(), AudioError> {
        let extra = self.extra.pause();
        self.main.pause().and(extra)
    }
    fn resume(&self) -> Result<(), AudioError> {
        let extra = self.extra.resume();
        self.main.resume().and(extra)
    }
    fn failure(&self) -> Option<String> {
        self.main.failure()
    }
}

/// Why a monitor that would share its device with an output is not opened.
pub const MONITOR_SAME_DEVICE: &str = "same device as the output";

/// The router's speaker-monitor state: the chosen device, the controls the
/// audio thread reads, and the open stream, if any.
struct MonitorSlot {
    /// The chosen device (a device id, as outputs take it); `None` is off.
    device: Option<String>,
    /// Monitor gain (f32 bits, `0.0..=4.0`, default 1.0), shared with every
    /// [`MonitorOutput`] this router opens so it survives a reopen.
    gain: Arc<AtomicU32>,
    /// Monitor mute, shared the same way.
    muted: Arc<AtomicBool>,
    /// The open monitor stream.
    handle: Option<Box<dyn StreamHandle>>,
    /// Why the chosen monitor is not open, when it could not be.
    refused: Option<String>,
    /// The config of the last output bus opened, which the monitor reuses
    /// when it is chosen mid-call.
    config: Option<StreamConfig>,
}

impl Default for MonitorSlot {
    fn default() -> Self {
        Self {
            device: None,
            gain: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
            muted: Arc::new(AtomicBool::new(false)),
            handle: None,
            refused: None,
            config: None,
        }
    }
}

/// One heard-audio tap slot per [`HeardConsumer`], indexed by
/// [`HeardConsumer::index`].
type HeardSlots = [TapSlot<PcmChunk>; HeardConsumer::COUNT];

/// Owns the audio backend + the open streams. Phase 2: N mic lanes / N output
/// buses. A mic opens at most once (mics are 1:1, never shared); an output
/// opens at most once and is summed across the calls routed to it.
/// Meters an observer lane's mic INPUT peak, then hands the samples to the
/// caller's sink unchanged. Used only by [`AudioRouter::open_input_with`],
/// whose lanes have no `MicLane` to do the metering the call path gets for
/// free — without it `mic_input_dbfs` on such a lane reads a permanent -60,
/// which is how the VOX calibration meter came to be dead outside a call.
///
/// Deliberately transparent: it never alters the samples, so the mic monitor
/// stays a pure observer. Unlike the call path it applies no input gain — the
/// observer lane has none to apply — so the level is the raw device peak.
struct MeteredInput {
    inner: Box<dyn InputSink>,
    peak: Arc<AtomicU32>,
    vox_power: Arc<AtomicU32>,
    vox: crate::VoxLevel,
    /// The rate `write` delivers at (the stream config's pipeline rate).
    rate: u32,
}

impl InputSink for MeteredInput {
    fn write(&mut self, samples: &[f32], meter: f32) {
        self.peak
            .store(crate::peak(samples).min(1.0).to_bits(), Ordering::Relaxed);
        let power = self.vox.update(samples, 1.0, self.rate);
        self.vox_power.store(power.to_bits(), Ordering::Relaxed);
        self.inner.write(samples, meter);
    }

    /// Forward the device-rate hook. A decorator that leaves this at its
    /// default body silently swallows the stage for whatever it wraps, and
    /// the symptom is "noise reduction does nothing" with nothing to see.
    fn device_rate_stage(&mut self, samples: &mut Vec<f32>, device_rate: u32) {
        self.inner.device_rate_stage(samples, device_rate);
    }
}

/// A device whose stream stopped and could not be rebuilt
/// ([`AudioRouter::stopped_output`], [`AudioRouter::stopped_mic`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoppedDevice {
    /// The device's name, as the device list shows it — what a UI names.
    pub name: String,
    /// Why the last rebuild failed, for the log and for anyone digging.
    pub reason: String,
}

/// The first stopped stream by device name, so a caller polling with several
/// stopped sees a stable answer rather than `HashMap` order.
fn first_stopped<'a>(
    slots: impl Iterator<Item = (&'a str, &'a dyn StreamHandle)>,
) -> Option<StoppedDevice> {
    slots
        .filter_map(|(name, handle)| {
            handle.failure().map(|reason| StoppedDevice {
                name: name.to_string(),
                reason,
            })
        })
        .min_by(|a, b| a.name.cmp(&b.name))
}

pub struct AudioRouter {
    backend: Box<dyn AudioBackend>,
    mics: HashMap<MicId, MicSlot>,
    outputs: HashMap<OutputId, OutSlot>,
    /// Live RX jitter-buffer configuration (iax-rxjb), shared with every bus
    /// this router opens so a change reaches a call in progress.
    rx_jitter: Arc<RxJitterSettings>,
    /// "Hold shrink" (see [`Mixer::with_shrink_hold`]), shared with every
    /// bus this router opens. [`AudioRouter::share_shrink_hold`] replaces it.
    shrink_hold: Arc<AtomicBool>,
    /// The heard taps (one per [`HeardConsumer`]) and the sent tap, kept so
    /// a bus or lane opened later gets them too.
    heard_taps: [Option<Tap<PcmChunk>>; HeardConsumer::COUNT],
    sent_tap: Option<Tap<PcmChunk>>,
    /// The speaker monitor.
    monitor: MonitorSlot,
}

impl AudioRouter {
    /// Construct a router over `backend`. The router owns the open streams so
    /// `Client`/`Manager` no longer do.
    #[must_use]
    pub fn new(backend: Box<dyn AudioBackend>) -> Self {
        Self {
            backend,
            mics: HashMap::new(),
            outputs: HashMap::new(),
            rx_jitter: Arc::new(RxJitterSettings::default()),
            shrink_hold: Arc::new(AtomicBool::new(false)),
            heard_taps: [None, None, None],
            sent_tap: None,
            monitor: MonitorSlot::default(),
        }
    }

    /// Install (or, with `None`, remove) the read-only recording taps: `heard`
    /// gets a copy of the final audio of every output bus carrying a call
    /// (an idle bus offers nothing, so two open buses never interleave in
    /// the receive lane), `sent` a copy of every
    /// frame a mic lane hands to a call. Reaches every open bus and lane, and
    /// every one opened after this. The audio thread never waits on them: a
    /// full tap drops and counts, a busy slot is skipped.
    ///
    /// `heard` is the [`HeardConsumer::Record`] slot; the other heard
    /// consumers are left exactly as they are.
    pub fn set_record_taps(&mut self, heard: Option<Tap<PcmChunk>>, sent: Option<Tap<PcmChunk>>) {
        self.set_heard_tap(HeardConsumer::Record, heard);
        for slot in self.mics.values() {
            slot.sent.set(sent.clone());
        }
        self.sent_tap = sent;
    }

    /// Install (or, with `None`, remove) one consumer's heard tap: a copy of
    /// the final audio of every output bus carrying a call. Reaches every
    /// open bus and every one opened after this, and leaves the other
    /// consumers' taps alone. The audio thread never waits on it.
    pub fn set_heard_tap(&mut self, who: HeardConsumer, tap: Option<Tap<PcmChunk>>) {
        for slot in self.outputs.values() {
            slot.heard[who.index()].set(tap.clone());
        }
        self.heard_taps[who.index()] = tap;
    }

    /// The contention counters of every open bus's heard slot and every open
    /// lane's sent slot: offers skipped because the slot's lock was busy. A
    /// recorder folds their growth into its lost count.
    #[must_use]
    pub fn record_contended_counters(&self) -> Vec<Arc<AtomicU64>> {
        self.outputs
            .values()
            .map(|s| s.heard[HeardConsumer::Record.index()].contended_counter())
            .chain(self.mics.values().map(|s| s.sent.contended_counter()))
            .collect()
    }

    /// Set the RX jitter-buffer configuration on every open bus and every bus
    /// opened after this (iax-rxjb). Clamped, never refused; applies to a call
    /// in progress on the next device callback.
    pub fn set_rx_jitter(&self, cfg: RxJitterConfig) {
        self.rx_jitter.set(cfg);
    }

    /// Read "hold shrink" from `hold` on every open bus and every bus
    /// opened after this. While it reads `true`, no received call's jitter
    /// buffer throws a frame away to shrink its cushion (an SSTV picture is
    /// airing). The owner keeps `hold` across engine rebuilds and stores
    /// into it directly; the audio thread only ever loads it.
    pub fn share_shrink_hold(&mut self, hold: Arc<AtomicBool>) {
        for slot in self.outputs.values() {
            if let Ok(mut m) = slot.mixer.lock() {
                m.set_shrink_hold_cell(Arc::clone(&hold));
            }
        }
        self.shrink_hold = hold;
    }

    /// The "hold shrink" cell every bus of this router reads.
    #[must_use]
    pub fn shrink_hold(&self) -> Arc<AtomicBool> {
        Arc::clone(&self.shrink_hold)
    }

    /// The RX jitter-buffer configuration the router is actually using —
    /// clamped, so this is what a client should render.
    #[must_use]
    pub fn rx_jitter(&self) -> RxJitterConfig {
        self.rx_jitter.get()
    }

    /// Enumerate the backend's devices (pass-through for caller-side device
    /// resolution in `Client::dial`).
    ///
    /// # Errors
    /// Propagates [`AudioError`] from the backend.
    pub fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError> {
        self.backend.devices()
    }

    /// The backend's default input device, if any.
    #[must_use]
    pub fn default_input(&self) -> Option<DeviceInfo> {
        self.backend.default_input()
    }

    /// The backend's default output device, if any.
    #[must_use]
    pub fn default_output(&self) -> Option<DeviceInfo> {
        self.backend.default_output()
    }

    /// Resolve a device by its `DeviceInfo.id` string against the enumerated list.
    fn resolve(&self, id: &str, dir: Direction) -> Result<DeviceInfo, AudioError> {
        self.backend
            .devices()?
            .into_iter()
            .find(|d| {
                d.id.as_str() == id && (d.direction == dir || d.direction == Direction::Duplex)
            })
            .ok_or_else(|| AudioError::DeviceNotFound(id.to_string()))
    }

    /// Open (or reuse) the mic lane, then the output bus, and return the
    /// call's channel ends. The mic opens first so a hands-free headset has
    /// switched rate before its speaker stream is built. A mic opens at most once; an output opens at most once and its
    /// `Mixer` gains one lane per call routed to it. Static wiring (Phase 2):
    /// the returned TX channel is wired straight into the mic lane's
    /// destination with a throwaway waker — Phase 3's `Manager` supplies the
    /// per-call run-loop waker and swaps the dest on `route()`.
    ///
    /// # Errors
    /// Propagates [`AudioError`] from device resolution / stream open.
    pub fn open_call(
        &mut self,
        mic: &MicId,
        out: &OutputId,
        config: StreamConfig,
    ) -> Result<CallAudio, AudioError> {
        // 1. Open or reuse the mic lane FIRST. A Bluetooth headset runs its
        // speaker in A2DP (44.1 kHz stereo) until its mic opens, when macOS
        // switches it to hands-free (16 kHz mono). A speaker stream built
        // before that switch is left at the old rate and stops for good, so
        // the device has to settle before its speaker opens.
        let mic_was_open = self.mics.contains_key(mic);
        self.ensure_mic(mic, config)?;

        // 2. Open or reuse the output bus, then add this call's RX lane. If it
        // fails, close a mic lane this call opened rather than leaving the
        // device held open by a call that never started.
        let (spk_tx, spk_rx) = channel::<RxFrame>();
        if let Err(e) = self.ensure_output(out, config) {
            if !mic_was_open {
                self.mics.remove(mic);
            }
            return Err(e);
        }
        let out_slot = self
            .outputs
            .get(out)
            .expect("output bus just ensured present");
        out_slot
            .mixer
            .lock()
            .expect("mixer mutex poisoned")
            .add_call(spk_rx);

        // 3. Wire this call's TX destination into the mic lane.
        let (mic_tx, mic_rx) = channel::<Vec<i16>>();
        let mic_slot = self.mics.get(mic).expect("mic lane just ensured present");
        let waker = throwaway_waker();
        // VOX pre-roll lead cell (iax-2733): owned by the call, handed to the
        // lane in the dest unit and back to the run-loop via CallAudio.
        let preroll_lead = Arc::new(AtomicU32::new(0));
        *mic_slot.dest.lock().expect("dest mutex poisoned") =
            Some((mic_tx, waker, Arc::clone(&preroll_lead)));
        // Static wiring: a freshly opened/routed mic is keyed.
        mic_slot.set_gate(true);

        Ok(CallAudio {
            tx_frames: mic_rx,
            rx_frames: spk_tx,
            preroll_lead,
        })
    }

    /// Open (or join) the output bus for a monitor-only call: register the
    /// call's RX channel on the bus mixer, and create — but do NOT wire — the
    /// call's TX channel. Returns the call's [`CallAudio`] (the run-loop ends),
    /// the parked TX `Sender` (handed to [`AudioRouter::bind_mic`] on `route`),
    /// and the bus slot id (kept by the `Manager` for `set_output`/teardown).
    ///
    /// A freshly dialed/adopted call is monitor-only: its RX mixes to the
    /// speaker, but no mic feeds it until `route()`.
    ///
    /// # Errors
    /// Propagates [`AudioError`] from device resolution / stream open.
    pub fn open_monitor_call(
        &mut self,
        out: &OutputId,
        config: StreamConfig,
    ) -> Result<(CallAudio, Sender<Vec<i16>>, crate::mixer::MixCallId), AudioError> {
        // RX side: open/join the bus and add this call's lane.
        let (spk_tx, spk_rx) = channel::<RxFrame>();
        self.ensure_output(out, config)?;
        let mix_id = self
            .outputs
            .get(out)
            .expect("output bus just ensured present")
            .mixer
            .lock()
            .expect("mixer mutex poisoned")
            .add_call(spk_rx);

        // TX side: the channel the run-loop drains; the matching Sender is
        // parked (no mic) until `route()` binds it to a mic lane. The pre-roll
        // lead cell (iax-2733) is owned by the call and carried into the mic
        // lane's dest unit when `route()`/`bind_mic` binds the Sender.
        let (mic_tx, mic_rx) = channel::<Vec<i16>>();
        Ok((
            CallAudio {
                tx_frames: mic_rx,
                rx_frames: spk_tx,
                preroll_lead: Arc::new(AtomicU32::new(0)),
            },
            mic_tx,
            mix_id,
        ))
    }

    /// Point a mic lane's swappable destination at a call's TX `Sender` + that
    /// call's run-loop `Waker` (the Q1 unit). Opens the mic lane if needed. Does
    /// NOT key the gate — the `Manager` keys explicitly. Re-binding atomically
    /// replaces any previous `(Sender, Waker)` on this mic.
    ///
    /// # Errors
    /// Propagates [`AudioError`] from device resolution / stream open.
    pub fn bind_mic(
        &mut self,
        mic: &MicId,
        dest: MicDestUnit,
        config: StreamConfig,
    ) -> Result<(), AudioError> {
        self.ensure_mic(mic, config)?;
        let slot = self.mics.get(mic).expect("mic lane just ensured present");
        *slot.dest.lock().expect("dest mutex poisoned") = Some(dest);
        Ok(())
    }

    /// Open (or reuse) a mic lane and wire it to `tx` with a throwaway waker,
    /// leaving the gate CLOSED — the "upgrade a monitor call to a transmit
    /// call, later" half of [`AudioRouter::open_monitor_call`], for run loops
    /// that own their own poll cadence and therefore have no waker to hand in
    /// (see [`AudioRouter::open_call`], whose static wiring this mirrors
    /// exactly apart from the gate).
    ///
    /// Deliberately does NOT key the gate: a caller reaching for this is
    /// opening a capture device at the moment the operator asked to transmit,
    /// and the ONLY thing allowed to key a mic is that caller's own explicit
    /// [`AudioRouter::set_gate`]. `preroll_lead` is the cell the call already
    /// owns (from `open_monitor_call`'s [`CallAudio`]), carried into the lane
    /// so VOX pre-roll accounting stays attached to the same call.
    ///
    /// # Errors
    /// Propagates [`AudioError`] from device resolution / stream open — which
    /// is the point: a machine with no usable capture device fails HERE, when
    /// transmit is first requested, rather than at call setup (so a
    /// receive-only session on such a machine still works).
    pub fn open_mic_lane(
        &mut self,
        mic: &MicId,
        tx: Sender<Vec<i16>>,
        preroll_lead: Arc<AtomicU32>,
        config: StreamConfig,
    ) -> Result<(), AudioError> {
        self.ensure_mic(mic, config)?;
        let slot = self.mics.get(mic).expect("mic lane just ensured present");
        *slot.dest.lock().expect("dest mutex poisoned") =
            Some((tx, throwaway_waker(), preroll_lead));
        Ok(())
    }

    /// Clear a mic lane's destination (monitor-only / unroute). The lane stays
    /// open but emits nothing until re-bound. No-op if the mic isn't open.
    pub fn unbind_mic(&mut self, mic: &MicId) {
        if let Some(slot) = self.mics.get(mic) {
            *slot.dest.lock().expect("dest mutex poisoned") = None;
        }
    }

    /// Set a mic lane's PTT gate (`true` = keyed). No-op if the mic isn't open.
    pub fn set_gate(&self, mic: &MicId, keyed: bool) {
        if let Some(slot) = self.mics.get(mic) {
            slot.set_gate(keyed);
        }
    }

    /// Queue an announcement on a mic lane's TX path (iax-e30d). The lane
    /// applies it on the capture callback per [`AnnouncePolicy`]. The caller is
    /// responsible for keying the lane (the announcement only transmits while
    /// the gate is open). Returns `None` if the mic isn't open. Replaces any
    /// announcement already playing on this lane.
    #[must_use]
    #[allow(clippy::needless_pass_by_value)] // Arc<[i16]> is the intended public API
    pub fn play_into_mic(
        &self,
        mic: &MicId,
        pcm: Arc<[i16]>,
        policy: crate::AnnouncePolicy,
    ) -> Option<crate::AnnounceHandle> {
        let slot = self.mics.get(mic)?;
        let (handle, cells) = crate::AnnounceHandle::new();
        let pcm_f32 = pcm.iter().map(|&s| f32::from(s) / 32_768.0).collect();
        *slot.inject.lock().expect("inject mutex") = Some(Inject {
            pcm: pcm_f32,
            policy,
            cells,
        });
        Some(handle)
    }

    /// Play a finite announcement onto an output bus only (local monitor; no
    /// TX, no keying). Chunks the PCM into 20 ms frames at `sample_rate`,
    /// registers a finite mixer lane, and returns a handle that completes when
    /// the bus drains it. `None` if the bus isn't open.
    #[must_use]
    #[allow(clippy::needless_pass_by_value)] // Arc<[i16]> is the intended public API
    pub fn play_into_bus(
        &self,
        out: &OutputId,
        pcm: Arc<[i16]>,
        sample_rate: u32,
    ) -> Option<crate::AnnounceHandle> {
        let slot = self.outputs.get(out)?;
        let (handle, cells) = crate::AnnounceHandle::new();
        let (tx, rx) = channel::<RxFrame>();
        for chunk in pcm.chunks(frame_samples(sample_rate)) {
            // An announcement has no sender clock: straight through, no buffer.
            let _ = tx.send(RxFrame::from(chunk.to_vec()));
        }
        drop(tx); // finite: sender closed so the lane ends when drained
        slot.mixer
            .lock()
            .expect("mixer mutex")
            .add_finite_call(rx, cells.done);
        Some(handle)
    }

    /// Move a call's RX lane from `from`'s bus to `to`'s bus (the `set_output`
    /// path), opening `to` if needed. Returns the new bus slot id. The per-call
    /// jitter `residual` on the old bus is DROPPED — accept a ≤20 ms glitch on
    /// a live bus change (Q3). No-op-ish if `from == to` (re-registers in place).
    ///
    /// # Errors
    /// Propagates [`AudioError`] from device resolution / stream open, or
    /// returns [`AudioError::DeviceNotFound`] if the call isn't on `from`.
    pub fn move_call_to_bus(
        &mut self,
        from: &OutputId,
        to: &OutputId,
        mix_id: crate::mixer::MixCallId,
        config: StreamConfig,
    ) -> Result<crate::mixer::MixCallId, AudioError> {
        let (rx, stats) = self
            .outputs
            .get(from)
            .and_then(|s| s.mixer.lock().ok().and_then(|mut m| m.take_call(mix_id)))
            .ok_or_else(|| AudioError::DeviceNotFound(from.as_str().to_string()))?;
        self.ensure_output(to, config)?;
        // The call's jitter counters travel with it: a bus change must not
        // read as a fresh call in the health line (iax-rxjb).
        Ok(self
            .outputs
            .get(to)
            .expect("output bus just ensured present")
            .mixer
            .lock()
            .expect("mixer mutex poisoned")
            .add_call_with_stats(rx, stats))
    }

    /// Add a caller-supplied RX `Receiver` to an output bus mixer, opening the
    /// bus if needed (the `Manager::adopt` path, where the inbound leg already
    /// owns its RX channel). Returns the bus slot id.
    ///
    /// # Errors
    /// Propagates [`AudioError`] from device resolution / stream open.
    pub fn add_rx_to_bus(
        &mut self,
        out: &OutputId,
        rx: Receiver<RxFrame>,
        config: StreamConfig,
    ) -> Result<crate::mixer::MixCallId, AudioError> {
        self.ensure_output(out, config)?;
        Ok(self
            .outputs
            .get(out)
            .expect("output bus just ensured present")
            .mixer
            .lock()
            .expect("mixer mutex poisoned")
            .add_call(rx))
    }

    /// Detach a call's RX lane from its bus and return its RX `Receiver` so it
    /// can be handed to the conference engine (the handset→conference live switch,
    /// iax-647d). Drops the per-call jitter `residual` (≤20 ms glitch, Q3).
    /// `None` if the bus or lane is gone.
    pub fn take_from_bus(
        &mut self,
        out: &OutputId,
        mix_id: crate::mixer::MixCallId,
    ) -> Option<Receiver<RxFrame>> {
        self.outputs
            .get(out)
            .and_then(|s| s.mixer.lock().ok().and_then(|mut m| m.take_call(mix_id)))
            .map(|(rx, _stats)| rx)
    }

    /// Remove a call's RX lane from its bus (hangup teardown). No-op if the bus
    /// or lane is gone.
    pub fn remove_from_bus(&mut self, out: &OutputId, mix_id: crate::mixer::MixCallId) {
        if let Some(slot) = self.outputs.get(out)
            && let Ok(mut m) = slot.mixer.lock()
        {
            m.remove_call(mix_id);
        }
    }

    /// Close a mic lane: drop the slot and hand back its stream handle. The
    /// stream closes when the handle drops — a caller holding a lock can
    /// carry it out and drop it later, because a `CoreAudio` stream drop can
    /// stall briefly.
    ///
    /// `None` if the mic isn't open OR still has a destination bound — a lane
    /// somebody is still transmitting through must not be pulled from under
    /// them, exactly as [`Self::close_output`] refuses a bus that still
    /// carries a lane. Unbind first ([`Self::unbind_mic`]) to close a lane you
    /// own. `Manager` never calls this — the IAX2 lifecycle keeps its lanes
    /// until the router drops.
    #[must_use]
    pub fn close_mic(&mut self, mic: &MicId) -> Option<Box<dyn StreamHandle>> {
        let bound = self.mics.get(mic).is_some_and(|slot| {
            slot.dest
                .lock()
                .expect("dest mutex poisoned")
                .as_ref()
                .is_some()
        });
        if bound {
            return None;
        }
        self.mics.remove(mic).map(|slot| slot.handle)
    }

    /// Close an output bus if nothing is mixed into it any more: drop the
    /// slot and hand back its stream handle (see [`Self::close_mic`] for why
    /// the handle comes back rather than being dropped here). `None` if the
    /// bus isn't open OR still has a lane on it — a bus shared with another
    /// call must not be pulled from under it.
    ///
    /// Closing the last bus also closes the speaker monitor's stream; the
    /// returned handle then carries both, and dropping or stopping it closes
    /// both. Its `failure` is the bus's.
    #[must_use]
    pub fn close_output(&mut self, out: &OutputId) -> Option<Box<dyn StreamHandle>> {
        if self.bus_call_count(out) != 0 {
            return None;
        }
        let handle = self.outputs.remove(out).map(|slot| slot.handle)?;
        self.reap_failed_monitor();
        if self.outputs.is_empty() {
            // The monitor plays only while some bus does. Its stream goes
            // back with the bus's, in one handle, so the caller drops both
            // outside its locks.
            if let Some(monitor) = self.close_monitor_stream() {
                return Some(Box::new(HandleBundle {
                    main: handle,
                    extra: monitor,
                }));
            }
        }
        Some(handle)
    }

    /// Open the output bus for `out` if it isn't already open.
    ///
    /// A bus whose stream stopped for good and carries no call is opened
    /// afresh: the device may be back, and keeping the dead slot would leave
    /// every later call without a speaker. One still carrying a call is left
    /// alone — reopening it would drop that call's mixer lane.
    fn ensure_output(&mut self, out: &OutputId, config: StreamConfig) -> Result<(), AudioError> {
        // Before the bus copies the heard taps, so a new bus never gets a
        // dead monitor's tap.
        self.reap_failed_monitor();
        if let Some(slot) = self.outputs.get(out) {
            if slot.handle.failure().is_none() || self.bus_call_count(out) != 0 {
                return Ok(());
            }
            self.outputs.remove(out);
        }
        let out_dev = self.resolve(out.as_str(), Direction::Output)?;
        if self.monitor.device.as_deref() == Some(out_dev.id.as_str()) {
            // The bus is taking the monitor's device: the monitor gives way
            // before the bus opens, so the device never has both streams.
            // Stopped here rather than handed back, because nothing on this
            // path returns a handle, and this call is about to block on
            // opening the same device anyway.
            if let Some(monitor) = self.close_monitor_stream() {
                monitor.stop();
            }
            self.monitor.refused = Some(MONITOR_SAME_DEVICE.to_string());
        }
        let mixer = Arc::new(Mutex::new(
            Mixer::new()
                .with_settings(Arc::clone(&self.rx_jitter))
                .with_shrink_hold(Arc::clone(&self.shrink_hold)),
        ));
        let bus = OutputBus::new(Arc::clone(&mixer), config.sample_rate);
        let rx_peak = bus.rx_peak();
        let rx_gain = bus.rx_gain();
        let rx_spectrum = bus.rx_spectrum();
        let rx_compress = bus.rx_compress();
        let rx_compress_level = bus.rx_compress_level();
        let heard: HeardSlots = HeardConsumer::ALL.map(|who| bus.heard_tap(who));
        for (slot, tap) in heard.iter().zip(&self.heard_taps) {
            slot.set(tap.clone());
        }
        let handle = self.backend.open_output(&out_dev, config, Box::new(bus))?;
        self.outputs.insert(
            out.clone(),
            OutSlot {
                handle,
                name: out_dev.name,
                mixer,
                rx_gain,
                rx_peak,
                rx_spectrum,
                rx_compress,
                rx_compress_level,
                heard,
            },
        );
        self.monitor.config = Some(config);
        // The monitor opens with the bus. Its failure is its own: it is
        // recorded in the monitor's state and never fails the bus.
        let _ = self.open_monitor_stream();
        Ok(())
    }

    /// Choose the speaker monitor's device (a device id, as outputs take
    /// it); `None` turns the monitor off. The monitor plays a listen-only
    /// copy of every output bus's heard audio on that device.
    ///
    /// Opens the stream now if any output bus is open, otherwise when the
    /// next bus opens; it closes when the last bus closes. If `device` is
    /// the device of an open bus, the monitor is not opened and its state
    /// is `Unavailable("same device as the output")`.
    ///
    /// The returned [`MonitorChange`] carries the monitor stream this call
    /// closed, to be dropped outside the caller's locks (as with
    /// [`Self::close_output`]), and whether the new choice opened: an error
    /// from resolving or opening the device when it opens now. The choice is
    /// kept either way, and the state reports the error as
    /// [`MonitorState::Unavailable`].
    pub fn set_monitor(&mut self, device: Option<&str>) -> MonitorChange {
        let unchanged = self.monitor.device.as_deref() == device;
        let healthy = self
            .monitor
            .handle
            .as_ref()
            .is_some_and(|h| h.failure().is_none());
        if unchanged && (healthy || device.is_none()) {
            return MonitorChange {
                closed: None,
                opened: Ok(()),
            };
        }
        let closed = self.close_monitor_stream();
        self.monitor.device = device.map(str::to_string);
        let opened = self.open_monitor_stream();
        MonitorChange { closed, opened }
    }

    /// Set the monitor's volume: `0.0..=4.0` (clamped; NaN reads as 0),
    /// default 1.0. Applies live and to every later monitor stream.
    pub fn set_monitor_gain(&self, gain: f32) {
        let g = if gain.is_nan() {
            0.0
        } else {
            gain.clamp(0.0, 4.0)
        };
        self.monitor.gain.store(g.to_bits(), Ordering::Relaxed);
    }

    /// The monitor's volume, as clamped.
    #[must_use]
    pub fn monitor_gain(&self) -> f32 {
        f32::from_bits(self.monitor.gain.load(Ordering::Relaxed))
    }

    /// Mute or unmute the monitor (default unmuted). A muted monitor keeps
    /// its stream open and keeps draining, so unmuting is instant.
    pub fn set_monitor_muted(&self, muted: bool) {
        self.monitor.muted.store(muted, Ordering::Relaxed);
    }

    /// Whether the monitor is muted.
    #[must_use]
    pub fn monitor_muted(&self) -> bool {
        self.monitor.muted.load(Ordering::Relaxed)
    }

    /// What the monitor is doing. A monitor stream that stopped for good (its
    /// device unplugged) reads as [`MonitorState::Unavailable`] with the
    /// stream's reason; the output buses are untouched by it.
    ///
    /// Noticing a failed stream here also takes its tap off every open bus,
    /// so no bus keeps building chunks for a receiver nobody drains.
    #[must_use]
    pub fn monitor_state(&self) -> MonitorState {
        if self.monitor_failed() {
            for slot in self.outputs.values() {
                slot.heard[HeardConsumer::Monitor.index()].set(None);
            }
        }
        if self.monitor.device.is_none() {
            return MonitorState::Off;
        }
        if let Some(why) = &self.monitor.refused {
            return MonitorState::Unavailable(why.clone());
        }
        match &self.monitor.handle {
            Some(h) => h
                .failure()
                .map_or(MonitorState::Playing, MonitorState::Unavailable),
            None => MonitorState::Off,
        }
    }

    /// Open the monitor stream if a device is chosen, a bus is open and the
    /// stream is not already playing. Records any refusal or failure in
    /// `monitor.refused`.
    fn open_monitor_stream(&mut self) -> Result<(), AudioError> {
        let Some(device) = self.monitor.device.clone() else {
            return Ok(());
        };
        let Some(config) = self.monitor.config.filter(|_| !self.outputs.is_empty()) else {
            return Ok(());
        };
        if let Some(h) = &self.monitor.handle {
            if h.failure().is_none() {
                return Ok(());
            }
            // Stopped for good: a new bus is a chance to try again. The dead
            // stream has no device left to release, so it stops at once.
            if let Some(dead) = self.close_monitor_stream() {
                dead.stop();
            }
        }
        self.monitor.refused = None;
        let dev = match self.resolve(&device, Direction::Output) {
            Ok(dev) => dev,
            Err(e) => {
                self.monitor.refused = Some(e.to_string());
                return Err(e);
            }
        };
        if self.outputs.keys().any(|o| o.as_str() == dev.id.as_str()) {
            self.monitor.refused = Some(MONITOR_SAME_DEVICE.to_string());
            return Ok(());
        }
        let (tap, rx) = astar_record::tap::tap_channel(MONITOR_TAP_CAPACITY);
        let source = MonitorOutput::new(
            config.sample_rate,
            rx,
            Arc::clone(&self.monitor.gain),
            Arc::clone(&self.monitor.muted),
        );
        match self.backend.open_output(&dev, config, Box::new(source)) {
            Ok(handle) => {
                self.monitor.handle = Some(handle);
                self.set_heard_tap(HeardConsumer::Monitor, Some(tap));
                Ok(())
            }
            Err(e) => {
                self.monitor.refused = Some(e.to_string());
                Err(e)
            }
        }
    }

    /// Close the monitor stream and remove its tap; the chosen device stays.
    /// Hands back the stream's handle rather than stopping it, so a caller
    /// can drop it outside its locks.
    #[must_use]
    fn close_monitor_stream(&mut self) -> Option<Box<dyn StreamHandle>> {
        self.set_heard_tap(HeardConsumer::Monitor, None);
        self.monitor.refused = None;
        self.monitor.handle.take()
    }

    /// Whether the monitor stream is open but has stopped for good.
    fn monitor_failed(&self) -> bool {
        self.monitor
            .handle
            .as_ref()
            .is_some_and(|h| h.failure().is_some())
    }

    /// Take a failed monitor's tap off every bus and out of the taps later
    /// buses get. The dead handle stays, so the state keeps its reason.
    fn reap_failed_monitor(&mut self) {
        if self.monitor_failed() {
            self.set_heard_tap(HeardConsumer::Monitor, None);
        }
    }

    /// Open the mic lane for `mic` if it isn't already open.
    ///
    /// Like [`Self::ensure_output`], a lane whose stream stopped for good is
    /// opened afresh, but only while nothing is bound to it.
    fn ensure_mic(&mut self, mic: &MicId, config: StreamConfig) -> Result<(), AudioError> {
        if let Some(slot) = self.mics.get(mic) {
            let bound = slot.dest.lock().expect("dest mutex poisoned").is_some();
            if slot.handle.failure().is_none() || bound {
                return Ok(());
            }
            self.mics.remove(mic);
        }
        let in_dev = self.resolve(mic.as_str(), Direction::Input)?;
        let dest: MicDest = Arc::new(Mutex::new(None));
        let gate = Arc::new(AtomicBool::new(false));
        let profile = Arc::new(Mutex::new(None));
        let profile_gen = Arc::new(AtomicU32::new(0));
        let inject: InjectCell = Arc::new(Mutex::new(None));
        let lane = MicLane::new(
            config.sample_rate,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::clone(&profile),
            Arc::clone(&profile_gen),
            Arc::clone(&inject),
        );
        // The lane owns gain/denoise/compress cells internally; fetch them so the
        // slot (and thus the router accessors) drive the same atomics.
        let gain = lane.gain_cell();
        let denoise = lane.denoise_flag();
        let compress = lane.compress_flag();
        let compress_level = lane.compress_level_cell();
        let tx_trim = lane.tx_trim_cell();
        let tx_peak = lane.tx_peak();
        let tx_spectrum = lane.tx_spectrum();
        let mic_input_peak = lane.mic_input_peak();
        let mic_vox_power = lane.mic_vox_power();
        let preroll_ms = lane.preroll_ms_cell();
        let denoise_status = lane.denoise_status_cell();
        let denoise_strength = lane.denoise_strength_cell();
        let sent = lane.record_tap();
        sent.set(self.sent_tap.clone());
        let overruns = Arc::new(AtomicU64::new(0));
        let handle =
            self.backend
                .open_input(&in_dev, config, Box::new(lane), Arc::clone(&overruns))?;
        self.mics.insert(
            mic.clone(),
            MicSlot {
                handle,
                name: in_dev.name,
                dest,
                gate,
                gain,
                denoise,
                compress,
                compress_level,
                tx_trim,
                profile,
                profile_gen,
                tx_peak,
                tx_spectrum,
                mic_input_peak,
                mic_vox_power,
                preroll_ms,
                overruns,
                denoise_status,
                denoise_strength,
                inject,
                sent,
            },
        );
        Ok(())
    }

    /// Open a call with caller-supplied sink/source (the `astar-iax` Phase-1
    /// path, where the µ-law sink needs the per-call PTT gate + run-loop waker
    /// built in `dial`). The router owns the resulting stream handles so the
    /// streams outlive the call thread. The injected sink/source already do
    /// their own framing/DSP, so the lane's `dest`/`mixer` cells are left
    /// inert for these slots.
    ///
    /// # Errors
    /// Propagates [`AudioError`] from device resolution / stream open.
    pub fn open_call_with(
        &mut self,
        mic: &MicId,
        out: &OutputId,
        config: StreamConfig,
        sink: Box<dyn InputSink>,
        source: Box<dyn OutputSource>,
    ) -> Result<(), AudioError> {
        let in_dev = self.resolve(mic.as_str(), Direction::Input)?;
        let out_dev = self.resolve(out.as_str(), Direction::Output)?;
        let overruns = Arc::new(AtomicU64::new(0));
        let in_handle = self
            .backend
            .open_input(&in_dev, config, sink, Arc::clone(&overruns))?;
        let out_handle = self.backend.open_output(&out_dev, config, source)?;
        self.mics.insert(
            mic.clone(),
            MicSlot {
                handle: in_handle,
                name: in_dev.name,
                dest: Arc::new(Mutex::new(None)),
                gate: Arc::new(AtomicBool::new(false)),
                gain: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
                denoise: Arc::new(AtomicBool::new(false)),
                compress: Arc::new(AtomicBool::new(false)),
                compress_level: Arc::new(AtomicU32::new(DEFAULT_COMPRESS_LEVEL.to_bits())),
                tx_trim: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
                profile: Arc::new(Mutex::new(None)),
                profile_gen: Arc::new(AtomicU32::new(0)),
                tx_peak: Arc::new(AtomicU32::new(0)),
                tx_spectrum: Arc::new(Mutex::new(SpectrumAnalyzer::new(config.sample_rate))),
                mic_input_peak: Arc::new(AtomicU32::new(0)),
                mic_vox_power: Arc::new(AtomicU32::new(0)),
                preroll_ms: Arc::new(AtomicU32::new(0)),
                overruns,
                // No `MicLane` on this path — the monitor and loopback sinks
                // are pure observers with no DSP chain — so this cell stays
                // at zero and reads back as `NotCapturing`. Nothing writes it.
                denoise_status: Arc::new(AtomicU64::new(0)),
                denoise_strength: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
                inject: Arc::new(Mutex::new(None)),
                sent: TapSlot::default(),
            },
        );
        self.outputs.insert(
            out.clone(),
            OutSlot {
                handle: out_handle,
                name: out_dev.name,
                mixer: Arc::new(Mutex::new(Mixer::new())),
                rx_gain: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
                rx_peak: Arc::new(AtomicU32::new(0)),
                rx_spectrum: Arc::new(Mutex::new(SpectrumAnalyzer::new(config.sample_rate))),
                rx_compress: Arc::new(AtomicBool::new(false)),
                rx_compress_level: Arc::new(AtomicU32::new(DEFAULT_COMPRESS_LEVEL.to_bits())),
                heard: Default::default(),
            },
        );
        Ok(())
    }

    /// Open a mic with a caller-supplied [`InputSink`] (the monitor-mode path,
    /// iax-2377). Unlike [`AudioRouter::ensure_mic`] this does not build a
    /// `MicLane` (no encode/TX/PTT) — the injected sink is a pure observer
    /// (spectrum + capture). The router owns the resulting stream handle so the
    /// stream outlives the caller, and the lane's `dest`/`gate`/profile cells
    /// are left inert for this slot. Errors if the mic is already open.
    ///
    /// # Errors
    /// Propagates [`AudioError`] from device resolution / stream open.
    pub fn open_input_with(
        &mut self,
        mic: &MicId,
        config: StreamConfig,
        sink: Box<dyn InputSink>,
    ) -> Result<(), AudioError> {
        let in_dev = self.resolve(mic.as_str(), Direction::Input)?;
        let overruns = Arc::new(AtomicU64::new(0));
        // Meter this lane's mic INPUT peak (iax-5c30) on the way past. The call
        // path does it inside `MicLane`; this path has no MicLane, so without
        // the wrapper the `mic_input_peak` cell registered below would never be
        // written and `mic_input_dbfs` would report a permanent -60. That is
        // exactly how the VOX calibration meter came to read nothing unless a
        // call happened to be up.
        let mic_input_peak = Arc::new(AtomicU32::new(0));
        let mic_vox_power = Arc::new(AtomicU32::new(0));
        let sink: Box<dyn InputSink> = Box::new(MeteredInput {
            inner: sink,
            peak: Arc::clone(&mic_input_peak),
            vox_power: Arc::clone(&mic_vox_power),
            vox: crate::VoxLevel::new(),
            rate: config.sample_rate,
        });
        let handle = self
            .backend
            .open_input(&in_dev, config, sink, Arc::clone(&overruns))?;
        self.mics.insert(
            mic.clone(),
            MicSlot {
                handle,
                name: in_dev.name,
                dest: Arc::new(Mutex::new(None)),
                gate: Arc::new(AtomicBool::new(false)),
                gain: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
                denoise: Arc::new(AtomicBool::new(false)),
                compress: Arc::new(AtomicBool::new(false)),
                compress_level: Arc::new(AtomicU32::new(DEFAULT_COMPRESS_LEVEL.to_bits())),
                tx_trim: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
                profile: Arc::new(Mutex::new(None)),
                profile_gen: Arc::new(AtomicU32::new(0)),
                tx_peak: Arc::new(AtomicU32::new(0)),
                tx_spectrum: Arc::new(Mutex::new(SpectrumAnalyzer::new(config.sample_rate))),
                mic_input_peak,
                mic_vox_power,
                preroll_ms: Arc::new(AtomicU32::new(0)),
                overruns,
                // No `MicLane` on this path — the monitor and loopback sinks
                // are pure observers with no DSP chain — so this cell stays
                // at zero and reads back as `NotCapturing`. Nothing writes it.
                denoise_status: Arc::new(AtomicU64::new(0)),
                denoise_strength: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
                inject: Arc::new(Mutex::new(None)),
                sent: TapSlot::default(),
            },
        );
        Ok(())
    }

    #[must_use]
    pub fn mic_count(&self) -> usize {
        self.mics.len()
    }

    #[must_use]
    pub fn output_count(&self) -> usize {
        self.outputs.len()
    }

    /// An output bus whose stream stopped and could not be rebuilt, or
    /// `None` while every speaker is playing.
    ///
    /// This is how a call that would otherwise be silently deaf gets said
    /// out loud: the stream worker rebuilds a stream whose device changed
    /// under it, and only reports here once every rebuild has failed. With
    /// more than one stopped, the first by device name is returned, so the
    /// answer does not flicker between polls.
    #[must_use]
    pub fn stopped_output(&self) -> Option<StoppedDevice> {
        first_stopped(
            self.outputs
                .values()
                .map(|slot| (slot.name.as_str(), slot.handle.as_ref())),
        )
    }

    /// A mic lane whose stream stopped and could not be rebuilt, or `None`
    /// while every mic is capturing. See [`Self::stopped_output`].
    #[must_use]
    pub fn stopped_mic(&self) -> Option<StoppedDevice> {
        first_stopped(
            self.mics
                .values()
                .map(|slot| (slot.name.as_str(), slot.handle.as_ref())),
        )
    }

    /// Number of calls mixed onto the given output bus (0 if not open).
    #[must_use]
    pub fn bus_call_count(&self, out: &OutputId) -> usize {
        self.outputs
            .get(out)
            .map_or(0, |s| s.mixer.lock().map_or(0, |m| m.call_count()))
    }

    /// Clone an open bus's cumulative RX-underrun cell so a consumer (the
    /// `Manager`, binding it into a call's snapshot) can read it live.
    /// `None` if the bus isn't open.
    #[must_use]
    pub fn bus_underruns_cell(&self, out: &OutputId) -> Option<Arc<AtomicU64>> {
        self.outputs
            .get(out)
            .and_then(|s| s.mixer.lock().ok().map(|m| m.underruns_cell()))
    }

    /// Clone one lane's live jitter-buffer counters off an open bus
    /// (iax-rxjb). `None` if the bus or the lane is gone.
    #[must_use]
    pub fn bus_jitter_cells(
        &self,
        out: &OutputId,
        mix_id: crate::mixer::MixCallId,
    ) -> Option<Arc<crate::mixer::RxJitterCells>> {
        self.outputs
            .get(out)
            .and_then(|s| s.mixer.lock().ok().and_then(|m| m.jitter_cells(mix_id)))
    }

    // --- per-mic controls (None if the mic isn't open) ---

    /// Set the capture gain on an open mic lane. No-op if the mic isn't open.
    pub fn set_mic_gain(&self, mic: &MicId, g: f32) {
        if let Some(s) = self.mics.get(mic) {
            s.gain.store(g.to_bits(), Ordering::Relaxed);
        }
    }
    /// Current capture gain on an open mic lane.
    #[must_use]
    pub fn mic_gain(&self, mic: &MicId) -> Option<f32> {
        self.mics
            .get(mic)
            .map(|s| f32::from_bits(s.gain.load(Ordering::Relaxed)))
    }
    /// Toggle noise reduction on an open mic lane. No-op if the mic isn't open.
    pub fn set_mic_denoise(&self, mic: &MicId, on: bool) {
        if let Some(s) = self.mics.get(mic) {
            s.denoise.store(on, Ordering::Relaxed);
        }
    }
    /// Toggle the compressor on an open mic lane. No-op if the mic isn't open.
    pub fn set_mic_compress(&self, mic: &MicId, on: bool) {
        if let Some(s) = self.mics.get(mic) {
            s.compress.store(on, Ordering::Relaxed);
        }
    }
    /// Set the compressor strength (0.0..=1.0, clamped) on an open mic lane. The
    /// lane re-tunes live on the audio thread. No-op if the mic isn't open.
    pub fn set_mic_compress_level(&self, mic: &MicId, level: f32) {
        if let Some(s) = self.mics.get(mic) {
            s.compress_level
                .store(level.clamp(0.0, 1.0).to_bits(), Ordering::Relaxed);
        }
    }
    /// Set the neural denoise strength (0.0..=1.0, clamped) on an open mic
    /// lane. `1.0` = full denoise, `0.0` = bypass. No-op if the mic isn't
    /// open.
    ///
    /// RNNoise has no strength parameter of its own, so this drives a
    /// delay-compensated dry/wet mix inside the stage — see
    /// `docs/design/noise-suppression.md`. It has no effect while the
    /// classical chain is running: there is no wet path to mix.
    pub fn set_mic_denoise_strength(&self, mic: &MicId, level: f32) {
        if let Some(s) = self.mics.get(mic) {
            s.denoise_strength
                .store(level.clamp(0.0, 1.0).to_bits(), Ordering::Relaxed);
        }
    }

    /// Current neural denoise strength on an open mic lane.
    #[must_use]
    pub fn mic_denoise_strength(&self, mic: &MicId) -> Option<f32> {
        self.mics
            .get(mic)
            .map(|s| f32::from_bits(s.denoise_strength.load(Ordering::Relaxed)))
    }

    /// Set the TX trim (0.0..=4.0, clamped; 1.0 = unity) on an open mic lane:
    /// the always-on final gain stage after the compressor (iax-750a). No-op if
    /// the mic isn't open.
    pub fn set_mic_tx_trim(&self, mic: &MicId, g: f32) {
        if let Some(s) = self.mics.get(mic) {
            s.tx_trim
                .store(g.clamp(0.0, 4.0).to_bits(), Ordering::Relaxed);
        }
    }
    /// Set the VOX pre-roll / look-back length (ms, clamped to
    /// `0..=MAX_PREROLL_MS`) on an open mic lane (iax-2733). `0` disables
    /// pre-roll (the lane keeps the cheap unkeyed early-return). No-op if the
    /// mic isn't open.
    pub fn set_mic_preroll_ms(&self, mic: &MicId, ms: u32) {
        if let Some(s) = self.mics.get(mic) {
            s.preroll_ms
                .store(ms.min(MAX_PREROLL_MS), Ordering::Relaxed);
        }
    }
    /// Current VOX pre-roll length (ms) on an open mic lane (iax-2733).
    #[must_use]
    pub fn mic_preroll_ms(&self, mic: &MicId) -> Option<u32> {
        self.mics
            .get(mic)
            .map(|s| s.preroll_ms.load(Ordering::Relaxed))
    }
    /// Cumulative cpal capture overruns on an open mic's input stream
    /// (iax-9e55): dropped input buffers (holes in the captured PCM), the lead
    /// suspect for choppy TX. `None` if the mic isn't open. A plain `u64` health
    /// counter, credential-free.
    #[must_use]
    pub fn mic_capture_overruns(&self, mic: &MicId) -> Option<u64> {
        self.mics
            .get(mic)
            .map(|s| s.overruns.load(Ordering::Relaxed))
    }
    /// Clone an open mic's cumulative capture-overrun cell (iax-9e55) so a
    /// consumer (e.g. the `Manager` binding it into a `Call`'s snapshot) can read
    /// it live. `None` if the mic isn't open. The cell is a plain `Arc<AtomicU64>`
    /// health counter, credential-free.
    #[must_use]
    pub fn mic_overruns_cell(&self, mic: &MicId) -> Option<Arc<AtomicU64>> {
        self.mics.get(mic).map(|s| Arc::clone(&s.overruns))
    }
    /// Push a calibrated per-mic profile onto an open lane (rebuilds its noise
    /// reducer on the audio thread next `write`). No-op if the mic isn't open.
    pub fn set_mic_profile(&self, mic: &MicId, profile: Option<MicProfile>) {
        if let Some(s) = self.mics.get(mic) {
            *s.profile.lock().expect("profile mutex") = profile;
            s.profile_gen.fetch_add(1, Ordering::Relaxed);
        }
    }
    /// Current TX level on an open mic lane in dBFS (post-DSP peak).
    #[must_use]
    pub fn mic_tx_dbfs(&self, mic: &MicId) -> Option<f32> {
        self.mics
            .get(mic)
            .map(|s| crate::peak_to_dbfs(f32::from_bits(s.tx_peak.load(Ordering::Relaxed))))
    }
    /// Copy the live TX spectrum (iax-2b09) of an open mic lane into `out_bins`
    /// (the SAME log-binned, peak-held dBFS values the mic monitor produces) and
    /// return the number of bins written. `None` if the mic isn't open. The lane
    /// feeds this analyzer the post-DSP, pre-encode TX PCM — a pure observer that
    /// never perturbs the outgoing call audio.
    #[must_use]
    pub fn mic_tx_spectrum(&self, mic: &MicId, out_bins: &mut [f32]) -> Option<usize> {
        self.mics
            .get(mic)
            .map(|s| s.tx_spectrum.lock().map_or(0, |sa| sa.copy_into(out_bins)))
    }
    /// The TX spectrum's frames after cursor `after`, and the next cursor
    /// ([`SpectrumAnalyzer::frames_since`]). `None` if the mic isn't open.
    #[must_use]
    pub fn mic_tx_spectrum_frames(
        &self,
        mic: &MicId,
        after: u64,
        frames: &mut [f32],
    ) -> Option<(usize, u64)> {
        let lane = self.mics.get(mic)?;
        let sa = lane.tx_spectrum.lock().ok()?;
        Some(sa.frames_since(after, frames))
    }
    /// Set the live TX spectrum peak-hold decay (dB/SECOND, clamped, iax-8616)
    /// on an open mic lane. Takes effect immediately on the lane's analyzer.
    /// No-op if the mic isn't open.
    pub fn set_mic_spectrum_decay(&self, mic: &MicId, db_per_sec: f32) {
        if let Some(s) = self.mics.get(mic)
            && let Ok(mut sa) = s.tx_spectrum.lock()
        {
            sa.set_decay_db_per_sec(db_per_sec);
        }
    }
    /// Current mic INPUT level on an open lane in dBFS (post-gain, pre-NR peak),
    ///
    /// NOTE for the observer lanes opened by [`AudioRouter::open_input_with`]:
    /// those apply no input gain (there is no `MicLane` to apply it), so their
    /// level is the raw device peak. On a call lane the same reading is
    /// post-gain. See [`MeteredInput`].
    /// metered CONTINUOUSLY even while unkeyed so VOX can key from silence
    /// (iax-5c30). Unlike `mic_tx_dbfs`, this does not floor when the PTT gate
    /// is closed.
    #[must_use]
    pub fn mic_input_dbfs(&self, mic: &MicId) -> Option<f32> {
        self.mics
            .get(mic)
            .map(|s| crate::peak_to_dbfs(f32::from_bits(s.mic_input_peak.load(Ordering::Relaxed))))
    }

    /// The loudness VOX judges on an open lane, in dBFS: the mean power of
    /// the same input [`AudioRouter::mic_input_dbfs`] peaks, over the last
    /// 50 ms ([`crate::VoxLevel`]). Same tap — post-gain, pre-denoise,
    /// metered continuously while unkeyed — and the same observer-lane
    /// caveat (no gain there). A click too short to matter barely moves it.
    #[must_use]
    pub fn mic_vox_dbfs(&self, mic: &MicId) -> Option<f32> {
        self.mics
            .get(mic)
            .map(|s| crate::power_to_dbfs(f32::from_bits(s.mic_vox_power.load(Ordering::Relaxed))))
    }

    /// Which mic noise-reduction chain is live on `mic`, and at what device
    /// rate (`docs/design/noise-suppression.md`). `None` when the mic is not
    /// open.
    ///
    /// Read-only and reported rather than inferred: the 48 kHz guard is
    /// otherwise invisible, and a mic that silently fell back to the
    /// classical chain is indistinguishable from a bug.
    #[must_use]
    pub fn mic_denoise_status(&self, mic: &MicId) -> Option<DenoiseStatus> {
        self.mics
            .get(mic)
            .map(|s| DenoiseStatus::from_bits(s.denoise_status.load(Ordering::Relaxed)))
    }

    // --- per-output controls (None if the bus isn't open) ---

    /// Set the output gain on an open bus (clamped `0.0..=4.0`: 100%..400%
    /// headroom for boosting a quiet station, iax-a4e7). No-op if the bus
    /// isn't open. `0.0` is a valid floor, not just a clamp boundary — the
    /// half-duplex RX-mute path relies on it to silence a bus outright.
    pub fn set_output_gain(&self, out: &OutputId, g: f32) {
        if let Some(s) = self.outputs.get(out) {
            s.rx_gain
                .store(g.clamp(0.0, 4.0).to_bits(), Ordering::Relaxed);
        }
    }
    /// Current output gain on an open bus.
    #[must_use]
    pub fn output_gain(&self, out: &OutputId) -> Option<f32> {
        self.outputs
            .get(out)
            .map(|s| f32::from_bits(s.rx_gain.load(Ordering::Relaxed)))
    }
    /// Current RX level on an open bus in dBFS (post-mix, post-gain peak).
    #[must_use]
    pub fn output_rx_dbfs(&self, out: &OutputId) -> Option<f32> {
        self.outputs
            .get(out)
            .map(|s| crate::peak_to_dbfs(f32::from_bits(s.rx_peak.load(Ordering::Relaxed))))
    }

    /// Copy the live RX spectrum (iax-2b09) of an open bus into `out_bins` (the
    /// SAME log-binned, peak-held dBFS values the mic monitor produces) and
    /// return the number of bins written. `None` if the bus isn't open. The bus
    /// feeds this analyzer the post-mix decoded RX PCM — a pure observer that
    /// never perturbs the audio handed to the output device.
    #[must_use]
    pub fn output_rx_spectrum(&self, out: &OutputId, out_bins: &mut [f32]) -> Option<usize> {
        self.outputs
            .get(out)
            .map(|s| s.rx_spectrum.lock().map_or(0, |sa| sa.copy_into(out_bins)))
    }

    /// The RX spectrum's frames after cursor `after`, and the next cursor
    /// ([`SpectrumAnalyzer::frames_since`]). `None` if the bus isn't open.
    #[must_use]
    pub fn output_rx_spectrum_frames(
        &self,
        out: &OutputId,
        after: u64,
        frames: &mut [f32],
    ) -> Option<(usize, u64)> {
        let bus = self.outputs.get(out)?;
        let sa = bus.rx_spectrum.lock().ok()?;
        Some(sa.frames_since(after, frames))
    }

    /// How many RX spectrum frames a second of sound gives. `None` if the bus
    /// isn't open.
    #[must_use]
    pub fn output_spectrum_fft_rate_hz(&self, out: &OutputId) -> Option<f32> {
        let bus = self.outputs.get(out)?;
        bus.rx_spectrum.lock().ok().map(|sa| sa.fft_rate_hz())
    }

    /// Upper edge (Hz) of the band [`Self::output_rx_spectrum`]'s bins cover.
    /// `None` if the bus isn't open.
    #[must_use]
    pub fn output_spectrum_hi_hz(&self, out: &OutputId) -> Option<f32> {
        let bus = self.outputs.get(out)?;
        bus.rx_spectrum.lock().ok().map(|sa| sa.hi_hz())
    }

    /// Set the live RX spectrum peak-hold decay (dB/SECOND, clamped, iax-8616)
    /// on an open output bus. Takes effect immediately on the bus's analyzer.
    /// No-op if the bus isn't open.
    pub fn set_output_spectrum_decay(&self, out: &OutputId, db_per_sec: f32) {
        if let Some(s) = self.outputs.get(out)
            && let Ok(mut sa) = s.rx_spectrum.lock()
        {
            sa.set_decay_db_per_sec(db_per_sec);
        }
    }

    /// Toggle RX/output compression on an open output bus (iax-a4e7 PHASE 1):
    /// reuses the mic-path [`Compressor`] (makeup gain included) on the
    /// OUTPUT bus, applied BEFORE the bus gain multiply in
    /// [`OutputBus::read`] so the 100-400% output-gain range amplifies the
    /// already-leveled signal, not the raw mix. Automatic leveling: quiet
    /// stations are brought UP toward the target via makeup gain, loud ones
    /// are squashed toward the threshold — the same DSP the mic path uses for
    /// TX, mirrored onto RX. No-op if the bus isn't open. Default OFF
    /// (byte-identical rule).
    pub fn set_output_compress(&self, out: &OutputId, on: bool) {
        if let Some(s) = self.outputs.get(out) {
            s.rx_compress.store(on, Ordering::Relaxed);
        }
    }
    /// Current RX/output compression toggle on an open bus.
    #[must_use]
    pub fn output_compress(&self, out: &OutputId) -> Option<bool> {
        self.outputs
            .get(out)
            .map(|s| s.rx_compress.load(Ordering::Relaxed))
    }
    /// Set the RX/output compression strength (0.0..=1.0, clamped) on an open
    /// bus. The bus re-tunes live on the audio thread. No-op if the bus isn't
    /// open.
    pub fn set_output_compress_level(&self, out: &OutputId, level: f32) {
        if let Some(s) = self.outputs.get(out) {
            s.rx_compress_level
                .store(level.clamp(0.0, 1.0).to_bits(), Ordering::Relaxed);
        }
    }
    /// Current RX/output compression strength on an open bus.
    #[must_use]
    pub fn output_compress_level(&self, out: &OutputId) -> Option<f32> {
        self.outputs
            .get(out)
            .map(|s| f32::from_bits(s.rx_compress_level.load(Ordering::Relaxed)))
    }
}

/// A throwaway `mio::Waker` for static Phase-2 wiring (the real per-call waker
/// arrives with the `Manager` in Phase 3). Falls back silently if the OS
/// can't build one — the lane just won't self-wake until a real dest is set.
fn throwaway_waker() -> Arc<mio::Waker> {
    let poll = mio::Poll::new().expect("mio Poll");
    Arc::new(mio::Waker::new(poll.registry(), mio::Token(0)).expect("mio Waker"))
}

/// The `OutputSource` for one physical output device, backed by a shared
/// [`Mixer`]. The router adds/removes call RX channels via the same `Arc`,
/// while the cpal output thread pulls summed audio through `read` (iax-42e9
/// phase 2).
pub struct OutputBus {
    mixer: Arc<Mutex<Mixer>>,
    rx_peak: Arc<AtomicU32>,
    rx_gain: Arc<AtomicU32>, // f32 bits, default 1.0 = unity
    /// Live RX spectrum (iax-2b09): the SAME log-binned, peak-held analyzer the
    /// mic monitor uses, fed the post-mix/post-gain decoded RX PCM in `read` so
    /// the harness can draw the spectrum of audio received from the node during
    /// a call. A pure observer — it never alters the audio handed to the device.
    /// It gets what the device plays and no more, so it runs at the speed of
    /// the sound: the samples `read` returns, and the silence of
    /// `played_silence`.
    rx_spectrum: Arc<Mutex<SpectrumAnalyzer>>,
    /// The part of a sample that `played_silence` still owes the spectrum, in
    /// units of one over the rate it is told.
    silence_owed: u64,
    /// RX/output compression toggle (iax-a4e7 PHASE 1), shared with the
    /// control side; default OFF (byte-identical rule).
    rx_compress: Arc<AtomicBool>,
    /// RX/output compression strength 0.0..=1.0 (f32 bits, default 0.90),
    /// shared with the control side; the bus re-tunes `comp` on the audio
    /// thread when it changes.
    rx_compress_level: Arc<AtomicU32>,
    /// Bits of the last compress level applied to `comp` (audio-thread-private;
    /// compared as bits so an unchanged cell is a cheap, exact no-op).
    applied_compress_level_bits: u32,
    /// The reused mic-path compressor, applied to the OUTPUT bus's POST-MIX
    /// (summed) audio for automatic RX leveling (iax-a4e7 PHASE 1) — this bus
    /// may carry more than one call's RX (`Mixer` sums every routed call
    /// before `read` ever sees it), so the compressor levels the crowd as a
    /// whole, not any one station individually. Owned by this bus (not
    /// shared) — only the cpal output thread ever calls `read`, exactly like
    /// `MicLane` owns its `comp` for the capture side.
    comp: Compressor,
    /// Sample rate this bus's `comp` is tuned for (needed to re-tune on a
    /// live level change), and the rate of every heard-tap chunk.
    sample_rate: u32,
    /// Heard-audio taps, one per [`HeardConsumer`]: a copy of exactly what
    /// the device got, offered at the end of `read`. Built only while some
    /// slot has a tap, and at most once per `read`.
    heard: HeardSlots,
    /// How many heard chunks `read` has built, so a test can pin "at most
    /// one per read, none without a tap".
    #[cfg(test)]
    chunks_built: usize,
}

impl OutputBus {
    /// Build a bus over a shared mixer; the router keeps the same `Arc` to
    /// add/remove call RX channels live. `sample_rate` seeds the RX spectrum
    /// analyzer (iax-2b09) and the RX compressor (iax-a4e7 PHASE 1).
    #[must_use]
    pub fn new(mixer: Arc<Mutex<Mixer>>, sample_rate: u32) -> Self {
        Self {
            mixer,
            rx_peak: Arc::new(AtomicU32::new(0)),
            rx_gain: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
            rx_spectrum: Arc::new(Mutex::new(SpectrumAnalyzer::new(sample_rate))),
            silence_owed: 0,
            rx_compress: Arc::new(AtomicBool::new(false)),
            rx_compress_level: Arc::new(AtomicU32::new(DEFAULT_COMPRESS_LEVEL.to_bits())),
            applied_compress_level_bits: DEFAULT_COMPRESS_LEVEL.to_bits(),
            comp: Compressor::with_params(
                sample_rate,
                CompressorParams::for_level(DEFAULT_COMPRESS_LEVEL),
            ),
            sample_rate,
            heard: Default::default(),
            #[cfg(test)]
            chunks_built: 0,
        }
    }

    /// The bus's heard-audio recording tap slot (shared; the router keeps
    /// it): the [`HeardConsumer::Record`] slot.
    #[must_use]
    pub fn record_tap(&self) -> TapSlot<PcmChunk> {
        self.heard_tap(HeardConsumer::Record)
    }

    /// One consumer's heard-audio tap slot (shared; the router keeps it).
    #[must_use]
    pub fn heard_tap(&self, who: HeardConsumer) -> TapSlot<PcmChunk> {
        self.heard[who.index()].clone()
    }

    /// Shared RX-peak cell for per-bus metering (f32 bits in an `AtomicU32`).
    #[must_use]
    pub fn rx_peak(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.rx_peak)
    }

    /// Shared output-gain cell for this bus (f32 bits, default 1.0 = unity).
    #[must_use]
    pub fn rx_gain(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.rx_gain)
    }

    /// Shared RX spectrum analyzer cell for this bus (iax-2b09).
    #[must_use]
    pub fn rx_spectrum(&self) -> Arc<Mutex<SpectrumAnalyzer>> {
        Arc::clone(&self.rx_spectrum)
    }

    /// Shared RX/output compression toggle for this bus (iax-a4e7 PHASE 1).
    #[must_use]
    pub fn rx_compress(&self) -> Arc<AtomicBool> {
        Arc::clone(&self.rx_compress)
    }

    /// Shared RX/output compression strength cell for this bus (f32 bits,
    /// 0.0..=1.0, default 0.90; iax-a4e7 PHASE 1).
    #[must_use]
    pub fn rx_compress_level(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.rx_compress_level)
    }
}

impl OutputSource for OutputBus {
    fn read(&mut self, out: &mut [f32]) -> usize {
        // The call count is read under the same lock as the mix, so the
        // heard tap below sees exactly whether this buffer carried a call.
        let (n, calls) = self
            .mixer
            .lock()
            .map_or((0, 0), |mut m| (m.read(out), m.call_count()));
        // iax-a4e7 PHASE 1: RX compression — reuse the mic-path Compressor
        // (makeup gain included) on the OUTPUT bus's POST-MIX (summed) audio
        // — `m.read` above already sums every call routed to this bus, so
        // this levels the crowd as a whole — applied BEFORE the bus gain
        // multiply below so the 100-400% output-gain range amplifies the
        // already-leveled signal rather than the raw mix. Off by default
        // (byte-identical rule).
        if self.rx_compress.load(Ordering::Relaxed) {
            let lvl_bits = self.rx_compress_level.load(Ordering::Relaxed);
            if lvl_bits != self.applied_compress_level_bits {
                self.comp.set_params(
                    self.sample_rate,
                    CompressorParams::for_level(f32::from_bits(lvl_bits)),
                );
                self.applied_compress_level_bits = lvl_bits;
            }
            self.comp.process(&mut out[..n]);
        }
        // Apply output gain before metering so the peak reflects post-gain audio.
        let g = f32::from_bits(self.rx_gain.load(Ordering::Relaxed));
        if (g - 1.0).abs() >= f32::EPSILON {
            for s in &mut out[..n] {
                *s = (*s * g).clamp(-1.0, 1.0);
            }
        }
        // Store the post-mix peak so a UI can show per-bus RX level.
        self.rx_peak
            .store(peak(&out[..n]).to_bits(), Ordering::Relaxed);
        // Zero the tail the mixer could not fill, so that a caller who plays
        // all of `out` plays clean silence rather than stale buffer content.
        out[n..].fill(0.0);
        // Recording: a copy of the `n` samples the device is actually fed,
        // from a bus carrying a call only. Never the zeroed tail: the output
        // path asks for more than one callback needs (on a resampled device,
        // the callback's share at the bus rate plus 512 samples of
        // headroom, in `fill_output`) and plays only
        // the first `n`, so the tail is request size, not silence anyone
        // heard. Offering it put up to 32 ms of invented silence into the
        // recording after every short read, which on a bare 80 ms EchoLink
        // lane was every packet (astar-rec-echolink-beat). The recorder's
        // aligner fills real underruns and the quiet between overs with
        // silence on its own 20 ms clock. Every open bus shares the one
        // heard tap, so an idle bus offering would interleave a second
        // stream into the receive lane. Never waits; nothing is built unless
        // a tap is installed.
        //
        // Each consumer (recorder, SSTV) has its own slot, so a full or busy
        // one only drops its own copy. The chunk is built once; the last
        // slot that wants it takes it, and only the ones before that get a
        // clone, so a lone recorder costs exactly what it did before.
        if calls > 0 && n > 0 {
            let wanted = self.heard.each_ref().map(TapSlot::has_tap);
            let mut left = wanted.iter().filter(|&&w| w).count();
            if left > 0 {
                #[cfg(test)]
                {
                    self.chunks_built += 1;
                }
                let mut chunk = Some(PcmChunk {
                    rate: self.sample_rate,
                    samples: out[..n].iter().map(|&s| quantise_sample(s)).collect(),
                });
                for (slot, _) in self.heard.iter().zip(wanted).filter(|(_, w)| *w) {
                    left -= 1;
                    if left == 0 {
                        slot.try_offer_from(|_| chunk.take());
                    } else {
                        slot.try_offer_from(|_| chunk.clone());
                    }
                }
            }
        }
        // The live RX spectrum (iax-2b09) gets the same `n` samples, for the
        // same reason: with the tail it ran up to four times too fast, with
        // silence between the pieces of sound. Its peak-hold only falls while
        // it is fed, so the silence of an underrun comes in `played_silence`.
        if let Ok(mut sa) = self.rx_spectrum.lock() {
            sa.push(&out[..n]);
        }
        n
    }

    /// Feed the spectrum the silence the device played, at the bus's rate, so
    /// that it goes on falling to the floor when receiving stops (iax-f53f).
    /// What doesn't come to a whole sample waits for the next call.
    fn played_silence(&mut self, samples: usize, rate: u32) {
        const SILENCE: [f32; 256] = [0.0; 256];
        let rate = u64::from(rate.max(1));
        let owed = self.silence_owed + samples as u64 * u64::from(self.sample_rate);
        self.silence_owed = owed % rate;
        #[allow(clippy::cast_possible_truncation)]
        let mut left = (owed / rate) as usize;
        if let Ok(mut sa) = self.rx_spectrum.lock() {
            while left > 0 {
                let n = left.min(SILENCE.len());
                sa.push(&SILENCE[..n]);
                left -= n;
            }
        }
    }
}

/// One voice frame is 20 ms (160 PCM samples at 8 kHz).
pub const VOICE_FRAME_MS: u32 = 20;

/// The f32 -> i16 PCM rounding every lane and tap shares: clamp, scale by
/// 32767, truncate toward zero.
#[allow(clippy::cast_possible_truncation)]
fn quantise_sample(s: f32) -> i16 {
    (s.clamp(-1.0, 1.0) * 32767.0) as i16
}

/// Samples per 20 ms voice frame at `sample_rate` (160 @ 8 kHz, 320 @ 16 kHz).
/// Wire byte size is per-format (`VoiceFormat::frame_bytes_20ms`).
#[must_use]
pub const fn frame_samples(sample_rate: u32) -> usize {
    (sample_rate / (1000 / VOICE_FRAME_MS)) as usize
}

/// Maximum VOX pre-roll / look-back the mic lane will retain and flush on
/// key-up (iax-2733). The look-back ring is sized to this bound; `preroll_ms`
/// selects how much of it to flush. 250 ms = 13 frames of 20 ms.
pub const MAX_PREROLL_MS: u32 = 250;

/// Capacity (in 20 ms frames) of the look-back ring at the maximum pre-roll.
/// `MAX_PREROLL_MS / VOICE_FRAME_MS`, rounded up. 250 / 20 = 12.5 → 13.
pub const MAX_PREROLL_FRAMES: usize = (MAX_PREROLL_MS as usize).div_ceil(VOICE_FRAME_MS as usize);

/// One mic-lane destination: the call's TX `Sender`, its run-loop `Waker`, and
/// its VOX pre-roll lead cell (iax-2733) — the three travel together so a live
/// re-route points the lane at the *new* call's sender, waker, AND lead cell
/// (iax-158c fix, extended). `None` = not routed (monitor-only / no call).
pub type MicDestUnit = (Sender<Vec<i16>>, Arc<mio::Waker>, Arc<AtomicU32>);

/// Shared current destination for a mic lane, swapped together on `route()`
/// (Q1, accepted).
pub type MicDest = Arc<Mutex<Option<MicDestUnit>>>;

/// One queued announcement on a mic lane (iax-e30d). The audio thread drains
/// `pcm` (8 kHz f32), flips `cells.done` when empty, and honors `cells.cancel`.
pub(crate) struct Inject {
    pub(crate) pcm: std::collections::VecDeque<f32>,
    pub(crate) policy: crate::AnnouncePolicy,
    pub(crate) cells: crate::announce::AnnounceCells,
}

/// Shared current announcement on a mic lane (`None` = none playing).
pub(crate) type InjectCell = Arc<Mutex<Option<Inject>>>;

/// What the device-rate stage decided on a callback, carried forward to
/// `write` on the same thread.
///
/// These three travel together — the hook sets them and `write` consumes
/// them, in that order, every callback — so they are one value rather than
/// three loose flags on the lane.
#[derive(Debug, Clone, Copy, Default)]
struct DeviceRateState {
    /// The hook published the VOX peak this callback, so `write` must not
    /// publish it again from pipeline-rate audio. See the tap comment there.
    peak_published: bool,
    /// The neural stage ran on the most recent callback.
    neural_active: bool,
    /// What `nr` was last built for, so a change of chain rebuilds it.
    nr_built_neural: bool,
    /// The rate the capture stream is delivering at, learned from the hook.
    /// `0` until the first capture callback — a lane driven straight through
    /// `write` (the null backend, tests) never learns one, and reports
    /// `NotCapturing` rather than guessing.
    device_rate: u32,
}

/// One capture device's DSP + framing path. Runs on the cpal input thread.
///
/// Chain: gain → `NoiseReducer` → `Compressor` → f32→i16 PCM → 20 ms
/// framing (re-homed from `metering.rs` + `audio_bridge.rs`), gated by a PTT
/// flag, and writes PCM frames into a **swappable current destination** (the
/// codec transcode is at the network edge, iax-31f7) — only while
/// Default compressor strength when a mic lane opens (iax-d9bb). 0.90 = punchy
/// radio voice; the control side adjusts it live via `set_mic_compress_level`.
const DEFAULT_COMPRESS_LEVEL: f32 = 0.90;

/// keyed. Phase 3's `route()` swaps the `(Sender, Waker)` unit.
pub struct MicLane {
    dest: MicDest,
    gate: Arc<AtomicBool>,
    sample_rate: u32,
    /// Samples per 20 ms frame at `sample_rate` (`frame_samples(sample_rate)`),
    /// cached so the hot path doesn't recompute it (iax-4348).
    frame_samples: usize,
    nr: NoiseReducer,
    comp: Compressor,
    denoise: Arc<AtomicBool>,
    compress: Arc<AtomicBool>,
    /// Compressor strength 0.0..=1.0 (f32 bits, default 0.90), shared with the
    /// control side; the lane re-tunes `comp` on the audio thread when it changes.
    compress_level: Arc<AtomicU32>,
    /// Bits of the last compress level applied to `comp` (audio-thread-private;
    /// compared as bits so an unchanged cell is a cheap, exact no-op).
    applied_compress_level_bits: u32,
    /// TX trim 0.0..=4.0 (f32 bits, default 1.0 = unity), shared with the
    /// control side (iax-750a). The always-on FINAL gain stage, applied after
    /// the compressor (so it defeats makeup gain) and before the TX peak /
    /// spectrum taps (meters show what is transmitted). A plain multiply — no
    /// retuning, so no `applied` shadow is needed.
    tx_trim: Arc<AtomicU32>,
    gain: Arc<AtomicU32>, // f32 bits, default 1.0
    tx_peak: Arc<AtomicU32>,
    /// Live TX spectrum (iax-2b09): the SAME log-binned, peak-held analyzer the
    /// mic monitor uses, fed the post-DSP f32 PCM in `dsp_quantize` so a harness
    /// can draw the outgoing-audio spectrum during a call. A pure observer — it
    /// never alters the TX stream.
    tx_spectrum: Arc<Mutex<SpectrumAnalyzer>>,
    /// Mic INPUT peak (f32 bits): post-gain, pre-NoiseReducer, metered every
    /// callback regardless of the gate, so VOX can key from silence
    /// (iax-5c30). Published from `device_rate_stage` on the capture path.
    mic_input_peak: Arc<AtomicU32>,
    /// VOX loudness (f32 bits, mean square over 50 ms) of the same input
    /// `mic_input_peak` peaks, published from the same two places.
    mic_vox_power: Arc<AtomicU32>,
    /// The windowed-power meter behind `mic_vox_power` (audio-thread-private).
    vox_level: crate::VoxLevel,
    /// The neural stage. Allocated at lane construction (on the control
    /// thread) whatever the flag says, because the device rate that decides
    /// whether it may run is only known once the stream opens — and by then
    /// we are on the audio thread, where allocating is not allowed.
    rnnoise: RnnoiseStage,
    /// `ASTAR_MIC_DENOISE`, read once per process.
    denoise_mode: DenoiseMode,
    /// What `device_rate_stage` decided this callback, read by `write`.
    stage: DeviceRateState,
    /// Latest voice-activity probability from the network, f32 bits.
    /// Telemetry only — deliberately not wired to VOX, which needs its own
    /// design and a migration for the saved threshold.
    voice_probability: Arc<AtomicU32>,
    /// Which chain is live, packed by `DenoiseStatus::to_bits`. Shared,
    /// because the router hands the lane to `open_input` and only keeps
    /// cells — the same arrangement as `mic_input_peak`.
    denoise_status: Arc<AtomicU64>,
    /// Neural denoise strength (f32 bits, `0.0..=1.0`). `1.0` = full,
    /// `0.0` = bypass. RNNoise has no strength parameter of its own, so this
    /// is a delay-compensated dry/wet mix inside the stage.
    denoise_strength: Arc<AtomicU32>,
    /// Calibrated per-mic profile, swapped off-thread; the audio thread rebuilds
    /// `nr` from it when `profile_gen` advances past `seen_gen`.
    profile: Arc<Mutex<Option<MicProfile>>>,
    /// Generation counter bumped by the control side on each profile swap.
    profile_gen: Arc<AtomicU32>,
    /// Last generation this lane applied (audio-thread-private; never shared).
    seen_gen: u32,
    buf_f32: Vec<f32>,
    buf_pcm: Vec<i16>,
    /// VOX pre-roll length in ms (iax-2733), shared with the control side.
    /// `0` = disabled: the lane keeps today's cheap unkeyed early-return.
    preroll_ms: Arc<AtomicU32>,
    /// Look-back ring of post-DSP PCM frames retained while unkeyed (Q1: the
    /// buffered audio is the same shape as the live transmitted stream). Sized
    /// to `MAX_PREROLL_FRAMES`; the newest `preroll_ms / 20` frames are flushed
    /// ahead of the live stream on key-up. Audio-thread-private.
    preroll_ring: std::collections::VecDeque<Vec<i16>>,
    /// Previous gate state (audio-thread-private) for FALSE→TRUE edge detection.
    prev_gate: bool,
    /// Active TX announcement injected ahead of the mic (iax-e30d).
    inject: InjectCell,
    /// Sent-audio recording tap: a copy of every frame handed to the call,
    /// pre-roll included. Built only while a tap is installed.
    sent: TapSlot<PcmChunk>,
}

impl MicLane {
    /// Build a lane for one capture device feeding the swappable `dest`,
    /// gated by `gate` (closed = monitor-only / unkeyed). `profile` +
    /// `profile_gen` are the shared cells the control side uses to push a
    /// calibrated per-mic profile onto the live lane; the lane rebuilds its
    /// `NoiseReducer` on the audio thread when the generation advances.
    /// `inject` is the shared cell for TX announcements (iax-e30d).
    #[must_use]
    pub(crate) fn new(
        sample_rate: u32,
        dest: MicDest,
        gate: Arc<AtomicBool>,
        profile: Arc<Mutex<Option<MicProfile>>>,
        profile_gen: Arc<AtomicU32>,
        inject: InjectCell,
    ) -> Self {
        // Seed the NR from the profile's current value (if any).
        let nr = match profile.lock().expect("profile mutex").as_ref() {
            Some(p) => NoiseReducer::from_profile(sample_rate, p),
            None => NoiseReducer::new(sample_rate),
        };
        // Shared with the stage so the probability is readable without
        // reaching through the lane from another thread.
        let vad_cell = Arc::new(AtomicU32::new(0));
        // Full strength by default: the checkbox means "clean up my mic",
        // and someone who wants less says so.
        let strength_cell = Arc::new(AtomicU32::new(1.0_f32.to_bits()));
        Self {
            dest,
            gate,
            sample_rate,
            frame_samples: frame_samples(sample_rate),
            nr,
            comp: Compressor::with_params(
                sample_rate,
                CompressorParams::for_level(DEFAULT_COMPRESS_LEVEL),
            ),
            denoise: Arc::new(AtomicBool::new(false)),
            compress: Arc::new(AtomicBool::new(false)),
            compress_level: Arc::new(AtomicU32::new(DEFAULT_COMPRESS_LEVEL.to_bits())),
            applied_compress_level_bits: DEFAULT_COMPRESS_LEVEL.to_bits(),
            tx_trim: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
            gain: Arc::new(AtomicU32::new(1.0_f32.to_bits())),
            tx_peak: Arc::new(AtomicU32::new(0)),
            tx_spectrum: Arc::new(Mutex::new(SpectrumAnalyzer::new(sample_rate))),
            mic_input_peak: Arc::new(AtomicU32::new(0)),
            mic_vox_power: Arc::new(AtomicU32::new(0)),
            vox_level: crate::VoxLevel::new(),
            rnnoise: RnnoiseStage::with_strength(Arc::clone(&vad_cell), Arc::clone(&strength_cell)),
            denoise_mode: DenoiseMode::from_env(),
            stage: DeviceRateState::default(),
            voice_probability: vad_cell,
            denoise_status: Arc::new(AtomicU64::new(0)),
            denoise_strength: strength_cell,
            profile,
            profile_gen,
            seen_gen: 0,
            buf_f32: Vec::with_capacity(2 * frame_samples(sample_rate)),
            buf_pcm: Vec::with_capacity(2 * frame_samples(sample_rate)),
            preroll_ms: Arc::new(AtomicU32::new(0)),
            preroll_ring: std::collections::VecDeque::with_capacity(MAX_PREROLL_FRAMES),
            prev_gate: false,
            inject,
            sent: TapSlot::default(),
        }
    }

    /// The lane's sent-audio recording tap slot (shared; the router keeps it).
    #[must_use]
    pub fn record_tap(&self) -> TapSlot<PcmChunk> {
        self.sent.clone()
    }

    /// Shared TX-peak cell for per-lane metering (f32 bits in an `AtomicU32`).
    #[must_use]
    pub fn tx_peak(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.tx_peak)
    }
    /// Shared live TX spectrum analyzer cell for this lane (iax-2b09).
    #[must_use]
    pub fn tx_spectrum(&self) -> Arc<Mutex<SpectrumAnalyzer>> {
        Arc::clone(&self.tx_spectrum)
    }
    /// Shared mic-INPUT-peak cell (f32 bits): continuous post-gain, pre-NR level
    /// for VOX (iax-5c30).
    #[must_use]
    pub fn mic_input_peak(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.mic_input_peak)
    }
    /// Shared VOX-loudness cell (f32 bits, mean square over 50 ms): the level
    /// VOX keys from. Same tap as [`MicLane::mic_input_peak`].
    #[must_use]
    pub fn mic_vox_power(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.mic_vox_power)
    }
    /// Latest voice-activity probability from the neural stage (f32 bits,
    /// `0.0..=1.0`). Telemetry: published so the question "would VAD-driven
    /// VOX beat peak-driven VOX?" can be answered from real recordings
    /// rather than argued. It drives nothing.
    #[must_use]
    pub fn voice_probability_cell(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.voice_probability)
    }

    /// Whether the neural stage ran on the most recent callback.
    #[must_use]
    pub fn neural_active(&self) -> bool {
        self.stage.neural_active
    }

    /// Neural denoise strength cell (f32 bits, `0.0..=1.0`; control side).
    #[must_use]
    pub fn denoise_strength_cell(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.denoise_strength)
    }

    /// Shared capability cell, packed by `DenoiseStatus::to_bits`.
    #[must_use]
    pub fn denoise_status_cell(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.denoise_status)
    }

    /// Which noise-reduction chain is live on this lane, and at what device
    /// rate — the read-only capability line
    /// (`docs/design/noise-suppression.md`).
    #[must_use]
    pub fn denoise_status(&self) -> DenoiseStatus {
        let chain = if self.stage.device_rate == 0 {
            DenoiseChain::NotCapturing
        } else if self.stage.neural_active {
            DenoiseChain::Neural
        } else if self.denoise.load(Ordering::Relaxed) && self.denoise_mode.allows_legacy() {
            DenoiseChain::FilterGate
        } else {
            DenoiseChain::Off
        };
        DenoiseStatus {
            device_rate: self.stage.device_rate,
            chain,
            // Measured: this lane has a stream and just processed a callback.
            live: true,
        }
    }

    /// Toggle cell for the noise reducer (control side).
    #[must_use]
    pub fn denoise_flag(&self) -> Arc<AtomicBool> {
        Arc::clone(&self.denoise)
    }
    /// Toggle cell for the compressor (control side).
    #[must_use]
    pub fn compress_flag(&self) -> Arc<AtomicBool> {
        Arc::clone(&self.compress)
    }
    /// Compressor strength cell (control side; f32 bits, 0.0..=1.0, default 0.90).
    #[must_use]
    pub fn compress_level_cell(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.compress_level)
    }
    /// TX trim cell (control side; f32 bits, 0.0..=4.0, default 1.0 = unity):
    /// the always-on final gain stage after the compressor (iax-750a).
    #[must_use]
    pub fn tx_trim_cell(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.tx_trim)
    }
    /// Capture-gain cell (f32 bits, default 1.0).
    #[must_use]
    pub fn gain_cell(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.gain)
    }
    /// VOX pre-roll length cell (ms; control side, default 0 = disabled,
    /// clamped to `0..=MAX_PREROLL_MS`).
    #[must_use]
    pub fn preroll_ms_cell(&self) -> Arc<AtomicU32> {
        Arc::clone(&self.preroll_ms)
    }

    /// Rebuild the noise reducer from a calibrated per-mic profile (per-mic
    /// notches), or reset to the generic filter when `None`. Called off the audio
    /// thread while idle / between calls; do not race a live `write`.
    pub fn set_profile(&mut self, profile: Option<&MicProfile>) {
        self.nr = match profile {
            Some(p) => NoiseReducer::from_profile(self.sample_rate, p),
            None => NoiseReducer::new(self.sample_rate),
        };
    }

    /// Run the full capture DSP chain (gain → NR → compress → i16 PCM) on
    /// `samples`, appending the quantized PCM samples to `self.buf_pcm` and
    /// publishing the post-DSP TX peak. Shared by the live (keyed) path and the
    /// unkeyed pre-roll capture path so both buffer exactly the same shape (Q1).
    fn dsp_quantize(&mut self, samples: &[f32], g: f32) {
        self.buf_f32.clear();
        if (g - 1.0).abs() < f32::EPSILON {
            self.buf_f32.extend_from_slice(samples);
        } else {
            self.buf_f32
                .extend(samples.iter().map(|&s| (s * g).clamp(-1.0, 1.0)));
        }
        if self.denoise.load(Ordering::Relaxed) {
            self.nr.process(&mut self.buf_f32);
        }
        if self.compress.load(Ordering::Relaxed) {
            // Re-tune to the current level if the control side changed it (rare;
            // a cheap exact bits compare on the hot path). Keeps envelope state.
            let lvl_bits = self.compress_level.load(Ordering::Relaxed);
            if lvl_bits != self.applied_compress_level_bits {
                self.comp.set_params(
                    self.sample_rate,
                    CompressorParams::for_level(f32::from_bits(lvl_bits)),
                );
                self.applied_compress_level_bits = lvl_bits;
            }
            self.comp.process(&mut self.buf_f32);
        }
        // iax-750a: TX trim — the always-on FINAL gain stage, after the
        // compressor (so it defeats makeup gain) and before the peak/spectrum
        // taps (meters show what is transmitted). Unity is skipped, same idiom
        // as the input-gain stage above.
        let trim = f32::from_bits(self.tx_trim.load(Ordering::Relaxed));
        if (trim - 1.0).abs() >= f32::EPSILON {
            for s in &mut self.buf_f32 {
                *s = (*s * trim).clamp(-1.0, 1.0);
            }
        }
        self.tx_peak
            .store(peak(&self.buf_f32).to_bits(), Ordering::Relaxed);
        // Feed the live TX spectrum (iax-2b09) with the post-DSP f32 PCM — the
        // same audio about to be quantized to i16 and sent — as a pure observer
        // that never alters the outgoing stream.
        if let Ok(mut sa) = self.tx_spectrum.lock() {
            sa.push(&self.buf_f32);
        }
        self.buf_pcm
            .extend(self.buf_f32.iter().map(|&s| quantise_sample(s)));
    }
}

impl InputSink for MicLane {
    /// Device-rate stage (`docs/design/noise-suppression.md`).
    ///
    /// Today it does one thing: publish the VOX input peak from here rather
    /// than from `write`. That is deliberately done BEFORE any denoiser is
    /// wired in, so the "peak is identical with denoise on and off"
    /// assertion is established while it is trivially true — and when it
    /// later breaks, the network is unambiguously why.
    ///
    /// It publishes two levels of the same gained input: the peak (for
    /// meters) and the 50 ms windowed power VOX keys from
    /// ([`crate::VoxLevel`]), so a single click cannot key the radio.
    ///
    /// Keeping VOX on raw audio is the decision the design argues at length.
    /// The VOX threshold (`audio.voxThresholdRMSDBFS`) is persisted and
    /// calibrated against the raw noise floor, measured from this same tap. Denoising upstream of it would silently change what a saved
    /// threshold means — and only while an unrelated checkbox happened to be
    /// ticked.
    ///
    /// The gain is a scalar, so `g × peak` before the resampler and after it
    /// agree to within resampler ripple: the tap changes rate without
    /// changing meaning.
    fn device_rate_stage(&mut self, samples: &mut Vec<f32>, device_rate: u32) {
        // The VOX tap FIRST, before anything touches the samples. This
        // ordering is the whole reason the tap moved here.
        let g = f32::from_bits(self.gain.load(Ordering::Relaxed));
        let input_peak = (g * peak(samples)).min(1.0);
        self.mic_input_peak
            .store(input_peak.to_bits(), Ordering::Relaxed);
        let power = self.vox_level.update(samples, g, device_rate);
        self.mic_vox_power.store(power.to_bits(), Ordering::Relaxed);
        self.stage.peak_published = true;
        self.stage.device_rate = device_rate;

        // The network runs when the operator asked for noise reduction, the
        // mode allows it, and the device gave us the one rate RNNoise is
        // defined at. A device that could not offer 48 kHz falls back to the
        // classical chain rather than being fed audio at a rate the network
        // was never trained on.
        self.stage.neural_active = self.denoise_mode.allows_neural()
            && device_rate == RNNOISE_RATE
            && self.denoise.load(Ordering::Relaxed);
        if self.stage.neural_active {
            self.rnnoise.process(samples);
        }
        self.denoise_status
            .store(self.denoise_status().to_bits(), Ordering::Relaxed);
    }

    #[allow(clippy::too_many_lines)] // iax-e30d inject block added; extract helper in follow-on
    fn write(&mut self, samples: &[f32], _meter: f32) {
        // Cheap atomic load on the hot path; only locks + rebuilds the NR when
        // the control side pushed a new profile (generation advanced).
        let cur_gen = self.profile_gen.load(Ordering::Relaxed);
        if cur_gen != self.seen_gen || self.stage.neural_active != self.stage.nr_built_neural {
            let p = self.profile.lock().expect("profile mutex");
            // The hum filter always. The gate only when the network is NOT
            // running: downstream of a denoiser its thresholds are
            // calibrated against a noise floor that has moved, and its
            // characteristic failure — chopping a soft onset — would be paid
            // for nothing. See `docs/design/noise-suppression.md`.
            self.nr = match (p.as_ref(), self.stage.neural_active) {
                (Some(p), true) => NoiseReducer::hum_only_from_profile(self.sample_rate, p),
                (Some(p), false) => NoiseReducer::from_profile(self.sample_rate, p),
                (None, true) => NoiseReducer::hum_only(self.sample_rate),
                (None, false) => NoiseReducer::new(self.sample_rate),
            };
            self.seen_gen = cur_gen;
            self.stage.nr_built_neural = self.stage.neural_active;
        }
        // Meter the mic INPUT level CONTINUOUSLY — post-gain, pre-NoiseReducer,
        // and BEFORE the unkeyed early-return — so a consumer's VOX can key from
        // silence (iax-5c30). Tap point rides the input-gain slider (VOX
        // sensitivity) and precedes the NR noise-gate (which would otherwise
        // suppress the soft speech onset VOX must detect).
        //
        // On the capture path `device_rate_stage` has already published it,
        // from audio upstream of any device-rate denoiser as well — see the
        // tap discussion in `docs/design/noise-suppression.md`. This arm is
        // what keeps every other driver of `write` metered: the null
        // backend, the router's own tests, and anything delivering
        // pipeline-rate audio with no capture callback in front of it.
        let g = f32::from_bits(self.gain.load(Ordering::Relaxed));
        if self.stage.peak_published {
            self.stage.peak_published = false;
        } else {
            let input_peak = (g * peak(samples)).min(1.0);
            self.mic_input_peak
                .store(input_peak.to_bits(), Ordering::Relaxed);
            let power = self.vox_level.update(samples, g, self.sample_rate);
            self.mic_vox_power.store(power.to_bits(), Ordering::Relaxed);
        }

        let keyed = self.gate.load(Ordering::Relaxed);
        // Pre-roll length (frames). 0 = disabled → keep today's cheap path.
        #[allow(clippy::cast_possible_truncation)]
        let preroll_frames = (self.preroll_ms.load(Ordering::Relaxed) / VOICE_FRAME_MS) as usize;

        if !keyed {
            self.prev_gate = false;
            self.buf_pcm.clear(); // drop partial tail on unkey
            if preroll_frames == 0 {
                // iax-2733: pre-roll disabled — the byte-for-byte legacy unkeyed
                // early-return. No ring, no unkeyed DSP, no allocation.
                self.preroll_ring.clear();
                return;
            }
            // iax-2733: pre-roll enabled — run the SAME DSP+encode the live path
            // uses (Q1: buffer post-DSP PCM so the onset is the same shape as
            // the transmitted stream) and retain the newest frames in the ring
            // INSTEAD of sending to dest. Cap to the configured pre-roll length.
            self.dsp_quantize(samples, g);
            while self.buf_pcm.len() >= self.frame_samples {
                let frame: Vec<i16> = self.buf_pcm.drain(..self.frame_samples).collect();
                if self.preroll_ring.len() == preroll_frames.min(MAX_PREROLL_FRAMES) {
                    self.preroll_ring.pop_front();
                }
                self.preroll_ring.push_back(frame);
            }
            self.buf_pcm.clear(); // drop any sub-frame tail
            return;
        }

        // Keyed. Snapshot the current destination (Sender + Waker, swapped
        // together by route() — Q1). Wake the *current* call's loop after
        // sending so voice flows promptly on a quiet link, across a live re-route.
        let dest = self.dest.lock().unwrap().clone();

        // FALSE→TRUE gate edge (key-up): flush the look-back ring AHEAD of the
        // live stream so the buffered speech onset isn't clipped (iax-2733).
        // Signal the run-loop (via the lead cell that travels with the dest) how
        // many frames lead the live stream so its media-clock ladder absorbs the
        // deliberate lead instead of re-anchoring.
        if !self.prev_gate {
            self.prev_gate = true;
            if preroll_frames > 0 {
                // Keep only the newest `preroll_frames` of the ring.
                while self.preroll_ring.len() > preroll_frames {
                    self.preroll_ring.pop_front();
                }
                if let Some((tx, _, lead)) = dest.as_ref() {
                    let flushed = self.preroll_ring.len();
                    if flushed > 0 {
                        // Publish the lead BEFORE the frames land so the run-loop
                        // sees it whichever order it polls (cell then channel).
                        #[allow(clippy::cast_possible_truncation)]
                        lead.fetch_add(flushed as u32, Ordering::Relaxed);
                        for frame in self.preroll_ring.drain(..) {
                            // Offered before the send: at teardown a recording may hold one frame the call never got.
                            self.sent.offer_with(|| PcmChunk {
                                rate: self.sample_rate,
                                samples: frame.clone(),
                            });
                            let _ = tx.send(frame);
                        }
                    }
                }
            }
            self.preroll_ring.clear();
        }

        // iax-e30d: apply a pending announcement. Seize replaces the captured
        // frame; MixUnder sums the announcement over it at the resolved gain.
        let mut work: std::borrow::Cow<[f32]> = std::borrow::Cow::Borrowed(samples);
        {
            let mut slot = self.inject.lock().expect("inject mutex");
            if let Some(inj) = slot.as_mut() {
                if inj.cells.cancel.load(Ordering::Relaxed) || inj.pcm.is_empty() {
                    inj.cells.done.store(true, Ordering::Relaxed);
                    *slot = None;
                } else {
                    let mut buf: Vec<f32> = match inj.policy {
                        crate::AnnouncePolicy::Seize => Vec::with_capacity(samples.len()),
                        crate::AnnouncePolicy::MixUnder { .. } => samples.to_vec(),
                    };
                    let lin = match inj.policy {
                        crate::AnnouncePolicy::Seize => 1.0,
                        crate::AnnouncePolicy::MixUnder { gain_db } => 10_f32.powf(gain_db / 20.0),
                    };
                    for i in 0..samples.len() {
                        let a = inj.pcm.pop_front().map_or(0.0, |s| s * lin);
                        match inj.policy {
                            crate::AnnouncePolicy::Seize => buf.push(a),
                            crate::AnnouncePolicy::MixUnder { .. } => {
                                buf[i] = (buf[i] + a).clamp(-1.0, 1.0);
                            }
                        }
                    }
                    if inj.pcm.is_empty() {
                        inj.cells.done.store(true, Ordering::Relaxed);
                    }
                    work = std::borrow::Cow::Owned(buf);
                }
            }
        }
        self.dsp_quantize(&work, g);
        if let Some((tx, waker, _)) = dest {
            let mut sent = false;
            while self.buf_pcm.len() >= self.frame_samples {
                let frame: Vec<i16> = self.buf_pcm.drain(..self.frame_samples).collect();
                // Offered before the send: at teardown a recording may hold one frame the call never got.
                self.sent.offer_with(|| PcmChunk {
                    rate: self.sample_rate,
                    samples: frame.clone(),
                });
                if tx.send(frame).is_ok() {
                    sent = true;
                }
            }
            if sent {
                let _ = waker.wake();
            }
        } else {
            // Not routed: keep at most a tail; never accumulate unbounded.
            if self.buf_pcm.len() >= self.frame_samples {
                self.buf_pcm.clear();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::stream::test_support_router;
    use crate::stream::test_support_router::NullBackend;

    #[test]
    fn frame_samples_is_20ms_at_any_rate() {
        assert_eq!(frame_samples(8_000), 160);
        assert_eq!(frame_samples(16_000), 320);
    }

    #[test]
    fn router_opens_one_mic_one_output_and_hands_back_call_audio() {
        let backend: Box<dyn crate::AudioBackend> = Box::new(NullBackend::new());
        let mut router = AudioRouter::new(backend);
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        let audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .expect("router opens streams");
        // The call side gets a TX receiver and an RX sender.
        let _tx_rx: &std::sync::mpsc::Receiver<Vec<i16>> = &audio.tx_frames;
        let _rx_tx: &std::sync::mpsc::Sender<RxFrame> = &audio.rx_frames;
        assert_eq!(router.mic_count(), 1);
        assert_eq!(router.output_count(), 1);
    }

    #[test]
    fn open_mic_exposes_a_zeroed_capture_overrun_counter() {
        // iax-9e55: an open mic lane owns a capture-overrun cell, readable by
        // value and as a shared Arc. The NullBackend never drops buffers, so the
        // count stays 0; an unopened mic reports `None`.
        let backend: Box<dyn crate::AudioBackend> = Box::new(NullBackend::new());
        let mut router = AudioRouter::new(backend);
        let mic = MicId::new("in:test");
        assert_eq!(router.mic_capture_overruns(&mic), None);
        assert!(router.mic_overruns_cell(&mic).is_none());
        let _audio = router
            .open_call(
                &mic,
                &OutputId::new("out:test"),
                crate::StreamConfig::default(),
            )
            .expect("router opens streams");
        assert_eq!(router.mic_capture_overruns(&mic), Some(0));
        // The Arc and the by-value read observe the same cell.
        let cell = router.mic_overruns_cell(&mic).expect("cell after open");
        cell.fetch_add(3, Ordering::Relaxed);
        assert_eq!(router.mic_capture_overruns(&mic), Some(3));
    }

    #[test]
    fn captured_frames_flow_through_the_lane_to_call_audio() {
        // The N-lane router builds its own MicLane (DSP + framing). Drive the
        // opened lane via the NullBackend control surface and assert a 160-byte
        // frame appears on the call's TX channel.
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let audio = router
            .open_call(
                &MicId::new("in:test"),
                &OutputId::new("out:test"),
                crate::StreamConfig::default(),
            )
            .unwrap();
        controls.push_mic(&[0.5_f32; 160]);
        assert_eq!(audio.tx_frames.recv().unwrap().len(), 160);
    }

    #[test]
    fn two_calls_sharing_one_output_open_the_speaker_once() {
        let backend: Box<dyn crate::AudioBackend> =
            Box::new(test_support_router::MultiNullBackend::new());
        let mut router = AudioRouter::new(backend);
        let out = OutputId::new("out:shared");
        let _a = router
            .open_call(&MicId::new("in:a"), &out, crate::StreamConfig::default())
            .unwrap();
        let _b = router
            .open_call(&MicId::new("in:b"), &out, crate::StreamConfig::default())
            .unwrap();
        assert_eq!(router.mic_count(), 2, "two distinct mics");
        assert_eq!(router.output_count(), 1, "shared speaker opened once");
        assert_eq!(
            router.bus_call_count(&out),
            2,
            "both calls mix to the one bus"
        );
    }

    #[test]
    fn a_shared_shrink_hold_reaches_open_and_later_buses() {
        let mut router = AudioRouter::new(Box::new(NullBackend::new()));
        let out = OutputId::new("out:test");
        let bus_cell =
            |router: &AudioRouter| router.outputs[&out].mixer.lock().unwrap().shrink_hold();
        let (_tx, rx) = channel::<RxFrame>();
        let id = router
            .add_rx_to_bus(&out, rx, StreamConfig::default())
            .expect("open");
        let hold = Arc::new(AtomicBool::new(false));
        router.share_shrink_hold(Arc::clone(&hold));
        assert!(
            Arc::ptr_eq(&bus_cell(&router), &hold),
            "the open bus reads it"
        );
        // Close the bus and open it again: the new mixer reads it too.
        router.remove_from_bus(&out, id);
        assert!(router.close_output(&out).is_some());
        let (_tx2, rx2) = channel::<RxFrame>();
        router
            .add_rx_to_bus(&out, rx2, StreamConfig::default())
            .expect("reopen");
        assert!(
            Arc::ptr_eq(&bus_cell(&router), &hold),
            "a later bus reads it"
        );
    }

    #[test]
    fn close_mic_drops_the_lane_and_returns_its_stream() {
        let mut router = AudioRouter::new(Box::new(NullBackend::new()));
        let mic = MicId::new("in:test");
        let (tx, _rx) = channel::<Vec<i16>>();
        router
            .open_mic_lane(
                &mic,
                tx,
                Arc::new(AtomicU32::new(0)),
                StreamConfig::default(),
            )
            .expect("open");
        assert_eq!(router.mic_count(), 1);
        router.unbind_mic(&mic);
        let handle = router.close_mic(&mic);
        assert!(
            handle.is_some(),
            "the stream handle comes back to be dropped by the caller"
        );
        assert_eq!(router.mic_count(), 0);
        assert!(router.close_mic(&mic).is_none(), "closing twice is a no-op");
        assert!(
            router.mic_tx_dbfs(&mic).is_none(),
            "a closed lane has no meter"
        );
    }

    /// A mic lane whose destination is still bound belongs to whoever bound
    /// it: closing it would drop the capture stream mid-transmission. The
    /// refusal mirrors `close_output`'s.
    #[test]
    fn close_mic_refuses_while_the_lane_is_bound() {
        let mut router = AudioRouter::new(Box::new(NullBackend::new()));
        let mic = MicId::new("in:test");
        let (tx, _rx) = channel::<Vec<i16>>();
        router
            .open_mic_lane(
                &mic,
                tx,
                Arc::new(AtomicU32::new(0)),
                StreamConfig::default(),
            )
            .expect("open");
        assert!(
            router.close_mic(&mic).is_none(),
            "a bound lane must not be closed out from under its owner"
        );
        assert_eq!(router.mic_count(), 1, "and the slot stays in place");
        router.unbind_mic(&mic);
        assert!(
            router.close_mic(&mic).is_some(),
            "unbinding first hands the stream back"
        );
        assert_eq!(router.mic_count(), 0);
    }

    #[test]
    fn close_output_refuses_while_a_lane_remains_and_closes_when_empty() {
        let mut router = AudioRouter::new(Box::new(NullBackend::new()));
        let out = OutputId::new("out:test");
        let (_audio, _mic_tx, mix_id) = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("open");
        assert!(
            router.close_output(&out).is_none(),
            "a bus with a lane stays open"
        );
        assert_eq!(router.output_count(), 1);
        router.remove_from_bus(&out, mix_id);
        assert!(router.close_output(&out).is_some());
        assert_eq!(router.output_count(), 0);
        assert!(
            router.close_output(&out).is_none(),
            "closing twice is a no-op"
        );
    }

    #[test]
    fn output_bus_reads_through_its_mixer() {
        use crate::mixer::Mixer;
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel();
        mixer.lock().unwrap().add_call(rx);
        let mut bus = OutputBus::new(Arc::clone(&mixer), 8_000);
        tx.send(RxFrame::from(vec![8000i16; 160])).unwrap();
        let mut out = [0.0_f32; 160];
        let n = crate::OutputSource::read(&mut bus, &mut out);
        assert_eq!(n, 160);
        assert!(out[0].abs() > 0.0);
    }

    #[test]
    fn output_bus_applies_rx_gain() {
        use crate::mixer::Mixer;
        use std::sync::atomic::Ordering;
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel();
        mixer.lock().unwrap().add_call(rx);
        let mut bus = OutputBus::new(Arc::clone(&mixer), 8_000);
        let gain = bus.rx_gain();
        gain.store(0.5_f32.to_bits(), Ordering::Relaxed); // half volume
        tx.send(RxFrame::from(vec![16000i16; 160])).unwrap();
        let mut out = [0.0_f32; 160];
        let n = crate::OutputSource::read(&mut bus, &mut out);
        assert_eq!(n, 160);
        let full = f32::from(16000i16) / 32768.0;
        assert!(
            (out[0] - 0.5 * full).abs() < 1e-3,
            "rx gain halves the bus output: {}",
            out[0]
        );
    }

    #[test]
    #[allow(clippy::cast_possible_truncation)]
    fn output_bus_gain_4x_saturates_cleanly_no_wrap() {
        // iax-a4e7: raising the output gain ceiling to 4.0 must SATURATE
        // full-scale audio, never wrap. `OutputBus::read` applies gain in the
        // f32 domain and clamps to [-1, 1] before anything downstream
        // converts to i16, so a hot i16::MAX/i16::MIN frame at gain 4.0 must
        // land exactly at the rails with no sign flip.
        use crate::mixer::Mixer;
        use std::sync::atomic::Ordering;
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel();
        mixer.lock().unwrap().add_call(rx);
        let mut bus = OutputBus::new(Arc::clone(&mixer), 8_000);
        let gain = bus.rx_gain();
        gain.store(4.0_f32.to_bits(), Ordering::Relaxed);
        // A full-scale frame alternating +max/-min so a wrap would flip sign.
        let frame: Vec<i16> = (0..160)
            .map(|i| if i % 2 == 0 { i16::MAX } else { i16::MIN })
            .collect();
        tx.send(RxFrame::from(frame)).unwrap();
        let mut out = [0.0_f32; 160];
        let n = crate::OutputSource::read(&mut bus, &mut out);
        assert_eq!(n, 160);
        for (i, &s) in out[..n].iter().enumerate() {
            assert!(
                (-1.0..=1.0).contains(&s),
                "sample {i} out of [-1,1] at gain 4.0: {s}"
            );
            if i % 2 == 0 {
                assert!(
                    s > 0.0,
                    "even sample must stay positive (no sign flip): {s}"
                );
                assert!((s - 1.0).abs() < 1e-6, "even sample saturates at +1.0: {s}");
            } else {
                assert!(s < 0.0, "odd sample must stay negative (no sign flip): {s}");
                assert!((s + 1.0).abs() < 1e-6, "odd sample saturates at -1.0: {s}");
            }
        }
        // Mirror the downstream f32 -> i16 device conversion (stream.rs's
        // `fill_output` I16 path) to prove the FULL chain saturates end to
        // end, not just the bus's own clamp.
        let device: Vec<i16> = out[..n]
            .iter()
            .map(|s| (s.clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i16)
            .collect();
        for (i, &d) in device.iter().enumerate() {
            if i % 2 == 0 {
                assert_eq!(d, i16::MAX, "even sample rails at i16::MAX, no wrap: {d}");
            } else {
                assert!(
                    d < 0,
                    "odd sample stays negative through i16 conversion, no wrap: {d}"
                );
            }
        }
    }

    // --- iax-a4e7 PHASE 1: RX/output compression (automatic RX leveling) ---

    #[test]
    fn output_bus_rx_compression_off_is_byte_identical_to_gain_only_path() {
        // Default OFF (byte-identical rule): with rx_compress untouched, the
        // bus must produce EXACTLY the same samples the gain-only stage would
        // (bit-for-bit) — the compressor branch must be a true no-op, not
        // merely "quiet", when disabled.
        use crate::mixer::Mixer;
        use std::sync::atomic::Ordering;
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel();
        mixer.lock().unwrap().add_call(rx);
        let mut bus = OutputBus::new(Arc::clone(&mixer), 8_000);
        bus.rx_gain().store(1.5_f32.to_bits(), Ordering::Relaxed);
        let frame: Vec<i16> = (0..160).map(|i| (i * 97 % 4000) as i16 - 2000).collect();
        tx.send(RxFrame::from(frame.clone())).unwrap();
        let mut out = [0.0_f32; 160];
        let n = crate::OutputSource::read(&mut bus, &mut out);
        assert_eq!(n, 160);
        for (i, &s) in frame.iter().enumerate() {
            let expect = (f32::from(s) / 32768.0 * 1.5).clamp(-1.0, 1.0);
            assert_eq!(
                out[i].to_bits(),
                expect.to_bits(),
                "sample {i}: compression off must be an exact gain-only passthrough, got {} want {}",
                out[i],
                expect
            );
        }
    }

    #[test]
    #[allow(clippy::cast_precision_loss)] // n is a bounded 160-sample frame length
    fn output_bus_rx_compression_boosts_a_quiet_signal_toward_target() {
        // Leveling proof (iax-a4e7 PHASE 1): a steady, below-threshold signal
        // gets ONLY the compressor's makeup gain (no reduction, since it never
        // crosses the threshold) — so turning rx compression on must lift a
        // quiet station's RMS by (very close to) the makeup-gain ratio, not
        // just leave it alone. At the default strength (0.90): threshold
        // -26.4 dBFS, makeup 6.3 dB -> linear ratio 10^(6.3/20) ~= 2.065x.
        use crate::mixer::Mixer;
        use std::sync::atomic::Ordering;
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};

        fn run(compress_on: bool) -> f32 {
            let mixer = Arc::new(Mutex::new(Mixer::new()));
            let (tx, rx) = channel();
            mixer.lock().unwrap().add_call(rx);
            let mut bus = OutputBus::new(Arc::clone(&mixer), 8_000);
            if compress_on {
                bus.rx_compress().store(true, Ordering::Relaxed);
            }
            // A constant-amplitude "quiet" frame: 400/32768 ~= -38.3 dBFS,
            // comfortably below the -26.4 dBFS default threshold.
            tx.send(RxFrame::from(vec![400i16; 160])).unwrap();
            let mut out = [0.0_f32; 160];
            let n = crate::OutputSource::read(&mut bus, &mut out);
            assert_eq!(n, 160);
            // RMS of a constant-magnitude frame is just its magnitude.
            out[..n].iter().map(|s| s.abs()).sum::<f32>() / n as f32
        }

        let off = run(false);
        let on = run(true);
        let expected_ratio = 10f32.powf(6.3 / 20.0); // ~= 2.065
        let ratio = on / off;
        assert!(
            ratio > 1.5,
            "rx compression must materially boost a quiet signal's RMS: off={off} on={on} ratio={ratio}"
        );
        assert!(
            (ratio - expected_ratio).abs() < 0.05,
            "boost should match the makeup-gain ratio ~{expected_ratio}: got {ratio} (off={off} on={on})"
        );
    }

    #[test]
    #[allow(clippy::cast_possible_truncation)]
    fn output_bus_rx_compression_plus_gain_4x_stays_railed_clean_no_wrap() {
        // Saturation preserved: with RX compression ON *and* the bus gain at
        // its 4x ceiling (iax-a4e7), a full-scale alternating +max/-min frame
        // must still clamp cleanly to [-1, 1] downstream — no wrap, no sign
        // flip — exactly like `output_bus_gain_4x_saturates_cleanly_no_wrap`,
        // proving the two stages compose safely.
        use crate::mixer::Mixer;
        use std::sync::atomic::Ordering;
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel();
        mixer.lock().unwrap().add_call(rx);
        let mut bus = OutputBus::new(Arc::clone(&mixer), 8_000);
        bus.rx_compress().store(true, Ordering::Relaxed);
        bus.rx_gain().store(4.0_f32.to_bits(), Ordering::Relaxed);
        let frame: Vec<i16> = (0..160)
            .map(|i| if i % 2 == 0 { i16::MAX } else { i16::MIN })
            .collect();
        tx.send(RxFrame::from(frame)).unwrap();
        let mut out = [0.0_f32; 160];
        let n = crate::OutputSource::read(&mut bus, &mut out);
        assert_eq!(n, 160);
        for (i, &s) in out[..n].iter().enumerate() {
            assert!(
                (-1.0..=1.0).contains(&s),
                "sample {i} out of [-1,1] with compression+4x gain: {s}"
            );
        }
        let device: Vec<i16> = out[..n]
            .iter()
            .map(|s| (s.clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i16)
            .collect();
        for (i, &d) in device.iter().enumerate() {
            if i % 2 == 0 {
                assert!(d >= 0, "even sample must stay non-negative, no wrap: {d}");
            } else {
                assert!(d <= 0, "odd sample must stay non-positive, no wrap: {d}");
            }
        }
    }

    #[test]
    fn router_set_output_compress_level_clamps_to_0_1() {
        // Mirrors `router_set_output_gain_clamps_to_0_4`: the router enforces
        // the same [0.0, 1.0] ceiling as ConsoleSession/Station.
        let backend: Box<dyn crate::AudioBackend> = Box::new(NullBackend::new());
        let mut router = AudioRouter::new(backend);
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        let _audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .unwrap();
        assert_eq!(
            router.output_compress(&out),
            Some(false),
            "compression defaults OFF"
        );
        router.set_output_compress(&out, true);
        assert_eq!(router.output_compress(&out), Some(true));
        router.set_output_compress_level(&out, 5.0); // way over
        assert_eq!(router.output_compress_level(&out), Some(1.0));
        router.set_output_compress_level(&out, -1.0);
        assert_eq!(router.output_compress_level(&out), Some(0.0));
    }

    // Q1 accepted: dest payload is (Sender, Arc<mio::Waker>, lead cell). A test
    // waker over a throwaway mio::Poll registry; `wake()` is a no-op observable
    // side effect here. The lead cell (iax-2733) is a fresh throwaway.
    fn test_dest(tx: std::sync::mpsc::Sender<Vec<i16>>) -> MicDestUnit {
        test_dest_with_lead(tx).0
    }

    /// Like `test_dest` but also returns the pre-roll lead cell so a test can
    /// assert how many frames the lane flushed AHEAD of the live stream on a
    /// key-up edge (iax-2733).
    fn test_dest_with_lead(
        tx: std::sync::mpsc::Sender<Vec<i16>>,
    ) -> (MicDestUnit, std::sync::Arc<AtomicU32>) {
        let poll = mio::Poll::new().unwrap();
        let waker = std::sync::Arc::new(mio::Waker::new(poll.registry(), mio::Token(0)).unwrap());
        let lead = std::sync::Arc::new(AtomicU32::new(0));
        ((tx, waker, std::sync::Arc::clone(&lead)), lead)
    }

    #[test]
    fn mic_lane_emits_160_byte_frames_only_while_keyed_to_current_dest() {
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(std::sync::atomic::AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );

        // No dest set + not keyed → nothing emitted.
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);

        // Wire a destination (Sender + Waker) + key up → one 160-byte frame.
        let (tx, rx) = channel();
        *dest.lock().unwrap() = Some(test_dest(tx));
        gate.store(true, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        assert_eq!(rx.recv().unwrap().len(), 160);
    }

    /// The VOX invariant (milestone 4 of `docs/design/noise-suppression.md`).
    ///
    /// `mic_input_peak` is what VOX keys from, what `VoxBackgroundCheck`
    /// calibrates against, and what the persisted `voxThresholdDBFS` is
    /// measured in. It must not move when noise reduction is toggled — a
    /// saved threshold that means one thing on Monday and another on Tuesday
    /// because an unrelated checkbox was ticked is exactly the situation
    /// CLAUDE.md's config-version rule says owes a translation, and a
    /// noise-reduction feature should not be spending a config version.
    ///
    /// This assertion landed one milestone before the network, while it was
    /// trivially true. It is not trivial any more: the sub-assertion below
    /// proves the network really ran in the `on` arm, so the peak identity
    /// is being tested against something rather than against nothing.
    #[test]
    #[allow(clippy::cast_precision_loss)] // sample indices into f32, test signal only
    fn vox_input_peak_is_identical_with_denoise_on_and_off() {
        use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
        use std::sync::{Arc, Mutex};

        // A soft onset — the case iax-5c30 moved the tap for in the first
        // place, and the one a gate or a network would attenuate most.
        let onset: Vec<f32> = (0..480)
            .map(|i| {
                let env = (i as f32 / 480.0).powi(2);
                (std::f32::consts::TAU * 300.0 * i as f32 / 48_000.0).sin() * 0.08 * env
            })
            .collect();

        // (peak published to VOX, samples the network handed onward, whether
        // the neural stage claimed this callback)
        let run = |denoise: bool| -> (f32, f32, Vec<f32>, bool) {
            let lane_dest = Arc::new(Mutex::new(None));
            let mut lane = MicLane::new(
                8_000,
                lane_dest,
                Arc::new(AtomicBool::new(false)),
                Arc::new(Mutex::new(None)),
                Arc::new(AtomicU32::new(0)),
                Arc::new(Mutex::new(None)),
            );
            lane.denoise_flag().store(denoise, Ordering::Relaxed);
            let cell = lane.mic_input_peak();
            let vox = lane.mic_vox_power();
            let mut buf = onset.clone();
            crate::InputSink::device_rate_stage(&mut lane, &mut buf, 48_000);
            let active = lane.neural_active();
            crate::InputSink::write(&mut lane, &buf, 0.0);
            (
                f32::from_bits(cell.load(Ordering::Relaxed)),
                f32::from_bits(vox.load(Ordering::Relaxed)),
                buf,
                active,
            )
        };

        let (on, on_vox, on_audio, on_active) = run(true);
        let (off, off_vox, off_audio, off_active) = run(false);

        // The test is only meaningful if the network actually ran.
        assert!(
            on_active,
            "the neural stage should be live at 48 kHz with the flag set"
        );
        assert!(!off_active, "and idle with the flag clear");
        assert_ne!(
            on_audio, off_audio,
            "the network ran but changed nothing — the identity below would be vacuous"
        );

        assert!(on > 0.0, "the tap must publish something for a real onset");
        assert!(
            (on - off).abs() < f32::EPSILON,
            "VOX input peak moved when noise reduction was toggled: {on} vs {off}"
        );
        // The windowed VOX loudness rides the same tap and must hold too.
        assert!(on_vox > 0.0, "the VOX level must see a real onset");
        assert!(
            (on_vox - off_vox).abs() < f32::EPSILON,
            "VOX loudness moved when noise reduction was toggled: {on_vox} vs {off_vox}"
        );
    }

    /// The lane's VOX loudness ignores a click and tracks a sustained tone,
    /// and means the same at 16 kHz and 48 kHz device rates. Post-gain, like
    /// the peak beside it.
    #[test]
    #[allow(clippy::cast_precision_loss)] // sample indices into f32, test signal only
    fn lane_vox_level_ignores_a_click_and_tracks_a_tone_at_any_device_rate() {
        use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
        use std::sync::{Arc, Mutex};
        let run = |rate: u32, signal: &dyn Fn(usize) -> f32, ms: u32| -> (f32, f32) {
            let mut lane = MicLane::new(
                8_000,
                Arc::new(Mutex::new(None)),
                Arc::new(AtomicBool::new(false)),
                Arc::new(Mutex::new(None)),
                Arc::new(AtomicU32::new(0)),
                Arc::new(Mutex::new(None)),
            );
            lane.gain_cell().store(0.5_f32.to_bits(), Ordering::Relaxed);
            let vox = lane.mic_vox_power();
            let mut loudest = 0.0_f32;
            let per_cb = (rate / 100) as usize; // 10 ms callbacks
            let total = (rate * ms / 1000) as usize;
            let all: Vec<f32> = (0..total)
                .map(|i| signal(i * 48_000 / rate as usize))
                .collect();
            for chunk in all.chunks(per_cb) {
                let mut buf = chunk.to_vec();
                crate::InputSink::device_rate_stage(&mut lane, &mut buf, rate);
                crate::InputSink::write(&mut lane, &buf, 0.0);
                loudest = loudest.max(f32::from_bits(vox.load(Ordering::Relaxed)));
            }
            (
                crate::power_to_dbfs(loudest),
                crate::power_to_dbfs(f32::from_bits(vox.load(Ordering::Relaxed))),
            )
        };
        // A 5 ms full-scale click 100 ms into silence (index in 48 kHz ticks).
        let click = |i: usize| {
            if (4_800..5_040).contains(&i) {
                1.0
            } else {
                0.0
            }
        };
        // A steady 300 Hz tone at 0.2 → 0.1 after the 0.5 gain → ≈ -23 dBFS RMS.
        let tone = |i: usize| 0.2 * (std::f32::consts::TAU * 300.0 * i as f32 / 48_000.0).sin();
        let tone_rms = 20.0 * (0.1_f32 / std::f32::consts::SQRT_2).log10();
        let mut tone_levels = Vec::new();
        for rate in [16_000, 48_000] {
            let (worst, end) = run(rate, &click, 300);
            // Peak after gain is 0.5 = -6 dBFS; the windowed level stays 10 dB under.
            assert!(worst < -15.0, "{rate} Hz: click read {worst} dBFS");
            assert!(end <= -59.9, "{rate} Hz: click not forgotten: {end}");
            let (_, at_150) = run(rate, &tone, 150);
            assert!(
                (at_150 - tone_rms).abs() < 0.5,
                "{rate} Hz: tone {at_150} dBFS at 150 ms, want ≈ {tone_rms}"
            );
            tone_levels.push(at_150);
        }
        assert!(
            (tone_levels[0] - tone_levels[1]).abs() < 0.2,
            "{tone_levels:?}"
        );
    }

    /// The gate steps aside for the network, and comes back when it stops.
    #[test]
    fn the_gate_is_dropped_only_while_the_neural_stage_runs() {
        use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
        use std::sync::{Arc, Mutex};

        let mut lane = MicLane::new(
            8_000,
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicBool::new(false)),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        let audio = vec![0.2_f32; 480];

        // Noise reduction off: classical chain, gate present.
        crate::InputSink::device_rate_stage(&mut lane, &mut audio.clone(), 48_000);
        crate::InputSink::write(&mut lane, &audio, 0.0);
        assert!(
            lane.nr.has_gate(),
            "gate must be present with the network idle"
        );

        // On, at 48 kHz: network runs, gate stands down.
        lane.denoise_flag().store(true, Ordering::Relaxed);
        crate::InputSink::device_rate_stage(&mut lane, &mut audio.clone(), 48_000);
        crate::InputSink::write(&mut lane, &audio, 0.0);
        assert!(lane.neural_active(), "network should be live");
        assert!(
            !lane.nr.has_gate(),
            "gate must stand down while the network runs"
        );

        // On, but the device could not give us 48 kHz: fall back to the
        // classical chain, gate and all. This is the 48 kHz guard.
        crate::InputSink::device_rate_stage(&mut lane, &mut audio.clone(), 44_100);
        crate::InputSink::write(&mut lane, &audio, 0.0);
        assert!(
            !lane.neural_active(),
            "the network must not run at 44.1 kHz"
        );
        assert!(lane.nr.has_gate(), "the fallback chain keeps its gate");

        // And back off entirely.
        lane.denoise_flag().store(false, Ordering::Relaxed);
        crate::InputSink::device_rate_stage(&mut lane, &mut audio.clone(), 48_000);
        crate::InputSink::write(&mut lane, &audio, 0.0);
        assert!(lane.nr.has_gate());
    }

    /// The VAD probability is published as telemetry when the network runs.
    #[test]
    #[allow(clippy::cast_precision_loss)] // sample indices into f32, test signal only
    fn voice_probability_is_published_while_the_network_runs() {
        use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
        use std::sync::{Arc, Mutex};
        let mut lane = MicLane::new(
            8_000,
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicBool::new(false)),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        lane.denoise_flag().store(true, Ordering::Relaxed);
        let cell = lane.voice_probability_cell();

        let speechy: Vec<f32> = (0..480 * 6)
            .map(|i| {
                let t = i as f32 / 48_000.0;
                (0..4)
                    .map(|h| {
                        (std::f32::consts::TAU * 200.0 * (h + 1) as f32 * t).sin() / (h + 1) as f32
                    })
                    .sum::<f32>()
                    * 0.2
            })
            .collect();
        crate::InputSink::device_rate_stage(&mut lane, &mut speechy.clone(), 48_000);
        let p = f32::from_bits(cell.load(Ordering::Relaxed));
        assert!(
            (0.0..=1.0).contains(&p),
            "voice probability {p} out of range"
        );
    }

    /// Every other driver of `write` stays metered. `device_rate_stage` runs
    /// only on the capture path; the null backend and the router's own tests
    /// deliver pipeline-rate audio straight to `write`, and VOX must still
    /// see a level there.
    #[test]
    fn write_alone_still_publishes_the_vox_peak() {
        use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
        use std::sync::{Arc, Mutex};
        let mut lane = MicLane::new(
            8_000,
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicBool::new(false)),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        let cell = lane.mic_input_peak();
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.0);
        let p = f32::from_bits(cell.load(Ordering::Relaxed));
        assert!(
            (p - 0.5).abs() < 1e-6,
            "expected 0.5 from a direct write, got {p}"
        );
    }

    /// The `write` fallback arm publishes the VOX loudness too, at the lane's
    /// own pipeline rate: 60 ms of a constant 0.5 is a full window of power
    /// 0.25 (≈ -6 dBFS).
    #[test]
    fn write_alone_still_publishes_the_vox_level() {
        use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
        use std::sync::{Arc, Mutex};
        let mut lane = MicLane::new(
            8_000,
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicBool::new(false)),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        let cell = lane.mic_vox_power();
        for _ in 0..3 {
            crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.0);
        }
        let p = f32::from_bits(cell.load(Ordering::Relaxed));
        assert!((p - 0.25).abs() < 1e-4, "expected 0.25, got {p}");
    }

    #[test]
    fn mic_lane_swapping_dest_redirects_frames_and_waker() {
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(true));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(std::sync::atomic::AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        let (tx_x, rx_x) = channel();
        let (tx_y, rx_y) = channel();
        // Sender and Waker swap together as one unit (Q1).
        *dest.lock().unwrap() = Some(test_dest(tx_x));
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        assert_eq!(rx_x.recv().unwrap().len(), 160);
        // Swap to Y — frames (and the woken loop) now go to Y, not X.
        *dest.lock().unwrap() = Some(test_dest(tx_y));
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        assert_eq!(rx_y.recv().unwrap().len(), 160);
        assert!(rx_x.try_recv().is_err(), "old dest no longer receives");
    }

    // --- iax-750a: TX trim (always-on final gain stage after the compressor) ---

    /// Build a keyed lane feeding a throwaway dest, run one 160-sample frame of
    /// constant `input` through it (compression per `compress`, trim per `trim`
    /// — `None` leaves the cell at its default), and return the post-DSP TX
    /// peak plus the emitted PCM frame.
    fn run_lane_frame(input: f32, compress: bool, trim: Option<f32>) -> (f32, Vec<i16>) {
        run_lane_frame_with_gain(input, compress, trim, None)
    }

    /// [`run_lane_frame`] with an optional capture-gain override (default
    /// unity when `None`) — used to exercise `set_mic_gain`'s boost path the
    /// same way `trim` exercises the TX-trim stage.
    fn run_lane_frame_with_gain(
        input: f32,
        compress: bool,
        trim: Option<f32>,
        gain: Option<f32>,
    ) -> (f32, Vec<i16>) {
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(true));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        lane.compress_flag().store(compress, Ordering::Relaxed);
        if let Some(t) = trim {
            lane.tx_trim_cell().store(t.to_bits(), Ordering::Relaxed);
        }
        if let Some(g) = gain {
            lane.gain_cell().store(g.to_bits(), Ordering::Relaxed);
        }
        let (tx, rx) = channel();
        *dest.lock().unwrap() = Some(test_dest(tx));
        crate::InputSink::write(&mut lane, &[input; 160], input);
        let peak = f32::from_bits(lane.tx_peak().load(Ordering::Relaxed));
        (peak, rx.recv().expect("keyed lane emits one frame"))
    }

    #[test]
    fn mic_lane_tx_trim_halves_post_compressor_output() {
        // With compression ON, a 0.5 trim halves what the compressor produced —
        // trim is the FINAL stage, after makeup gain, and the TX meter sees it.
        let (unity_peak, _) = run_lane_frame(0.5, true, Some(1.0));
        let (halved_peak, _) = run_lane_frame(0.5, true, Some(0.5));
        assert!(unity_peak > 0.0, "compressor output is nonzero");
        assert!(
            (halved_peak - 0.5 * unity_peak).abs() < 1e-6,
            "0.5 trim halves the post-compressor peak: unity={unity_peak} halved={halved_peak}"
        );
    }

    #[test]
    fn mic_lane_unity_tx_trim_is_bit_exact_passthrough() {
        // Unity trim must be indistinguishable from the stage not existing:
        // an untouched lane (default 1.0) and an explicit 1.0 emit the same
        // PCM samples, with and without compression.
        for compress in [false, true] {
            let (default_peak, default_frame) = run_lane_frame(0.5, compress, None);
            let (unity_peak, unity_frame) = run_lane_frame(0.5, compress, Some(1.0));
            assert_eq!(
                default_frame, unity_frame,
                "unity trim is bit-exact (compress={compress})"
            );
            assert_eq!(
                default_peak.to_bits(),
                unity_peak.to_bits(),
                "unity trim leaves the TX peak bit-exact (compress={compress})"
            );
        }
    }

    #[test]
    fn mic_lane_tx_trim_applies_with_compression_off() {
        // Trim is ALWAYS on — not scoped to the compressor. With compression
        // off, a 0.5 trim on a 0.5 input yields exactly a 0.25 peak.
        let (peak, _) = run_lane_frame(0.5, false, Some(0.5));
        assert!(
            (peak - 0.25).abs() < 1e-6,
            "0.5 trim halves the uncompressed 0.5 input: {peak}"
        );
    }

    #[test]
    fn mic_lane_tx_trim_boost_clamps_at_full_scale() {
        // Trim 2.0 boosts; a sample that would exceed full scale (0.8 * 2.0 =
        // 1.6) clamps to EXACTLY 1.0, like the input-gain stage.
        let (peak, frame) = run_lane_frame(0.8, false, Some(2.0));
        assert_eq!(
            peak.to_bits(),
            1.0_f32.to_bits(),
            "boosted peak clamps to exactly 1.0: {peak}"
        );
        // The emitted PCM is full scale too, not wrapped/overflowed.
        assert_eq!(frame[0], 32767, "PCM sample is full scale");
        // A boost that stays in range is NOT clamped: 0.3 * 2.0 = 0.6.
        let (peak, _) = run_lane_frame(0.3, false, Some(2.0));
        assert!(
            (peak - 0.6).abs() < 1e-6,
            "in-range boost is a plain doubling: {peak}"
        );
        // The new 400% ceiling: trim 4.0 on a hot 0.3 input (0.3 * 4.0 = 1.2)
        // still clamps to EXACTLY 1.0, not wraps/overflows.
        let (peak, frame) = run_lane_frame(0.3, false, Some(4.0));
        assert_eq!(
            peak.to_bits(),
            1.0_f32.to_bits(),
            "4.0 trim boosted peak clamps to exactly 1.0: {peak}"
        );
        assert_eq!(frame[0], 32767, "PCM sample is full scale at 4.0 trim");
    }

    #[test]
    fn mic_lane_capture_gain_boost_clamps_at_full_scale() {
        // set_mic_gain's own ceiling is enforced by the session/router
        // caller, not the lane — but the lane's saturation must still hold
        // for whatever gain lands on it. A hot 0.8 input at the new 400%
        // capture-gain ceiling (0.8 * 4.0 = 3.2) clamps to EXACTLY 1.0, no
        // trim involved, and no sample wraps to a bogus negative value.
        let (peak, frame) = run_lane_frame_with_gain(0.8, false, None, Some(4.0));
        assert_eq!(
            peak.to_bits(),
            1.0_f32.to_bits(),
            "4.0 mic gain boosted peak clamps to exactly 1.0: {peak}"
        );
        for (i, &s) in frame.iter().enumerate() {
            assert_eq!(
                s, 32767,
                "sample {i} must saturate to full scale, not wrap: {s}"
            );
        }
    }

    #[test]
    fn router_set_mic_tx_trim_clamps_out_of_range_input() {
        // The router setter clamps to 0.0..=4.0. Observed through the lane's
        // post-DSP TX meter (no getter — YAGNI): 10.0 clamps to 4.0 (a 0.2
        // input meters at 0.8, NOT full scale), and -1.0 clamps to 0.0
        // (silence).
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        // open_call keys the lane, so pushed mic audio runs dsp_quantize.
        let _audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .unwrap();
        router.set_mic_tx_trim(&mic, 10.0); // → 4.0
        controls.push_mic(&[0.2_f32; 160]);
        let dbfs = router.mic_tx_dbfs(&mic).expect("mic open");
        let expect = 20.0 * 0.8_f32.log10(); // 0.2 * 4.0
        assert!(
            (dbfs - expect).abs() < 0.05,
            "10.0 clamps to 4.0 (peak 0.8 = {expect} dBFS): {dbfs}"
        );
        router.set_mic_tx_trim(&mic, -1.0); // → 0.0
        controls.push_mic(&[0.4_f32; 160]);
        let dbfs = router.mic_tx_dbfs(&mic).expect("mic open");
        assert!(
            (dbfs + 60.0).abs() < 1e-3,
            "-1.0 clamps to 0.0: TX meter floors at -60: {dbfs}"
        );
    }

    #[test]
    fn router_set_output_gain_clamps_to_0_4() {
        // iax-a4e7: the router enforces the same [0.0, 4.0] ceiling as
        // ConsoleSession/Station — defense-in-depth for any caller that
        // reaches the router directly. 0.0 must still mute: the half-duplex
        // RX-mute path calls set_output_gain(0) and depends on it working.
        let backend: Box<dyn crate::AudioBackend> = Box::new(NullBackend::new());
        let mut router = AudioRouter::new(backend);
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        let _audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .unwrap();
        router.set_output_gain(&out, 5.0); // way over the new cap
        assert_eq!(router.output_gain(&out), Some(4.0), "5.0 clamps to 4.0");
        router.set_output_gain(&out, -1.0);
        assert_eq!(
            router.output_gain(&out),
            Some(0.0),
            "-1.0 clamps to 0.0 (mute)"
        );
        router.set_output_gain(&out, 0.0);
        assert_eq!(
            router.output_gain(&out),
            Some(0.0),
            "0.0 is a valid floor, still mutes"
        );
    }

    // --- iax-2733: VOX pre-roll / look-back buffer ---

    /// A PCM frame is silent iff every sample is 0.
    fn is_silent(frame: &[i16]) -> bool {
        frame.iter().all(|&s| s == 0)
    }

    #[test]
    fn preroll_disabled_keeps_cheap_unkeyed_early_return() {
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        // preroll_ms defaults to 0 (disabled). Push several UNKEYED non-silent
        // frames; with pre-roll off the lane must NOT buffer them (today's cheap
        // early-return) — nothing is retained.
        let (tx, rx) = channel();
        let (unit, lead) = test_dest_with_lead(tx);
        *dest.lock().unwrap() = Some(unit);
        for _ in 0..5 {
            crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        }
        // Key up and push ONE live frame.
        gate.store(true, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        // Exactly one (live) frame, zero pre-roll lead: no look-back was kept.
        let frames: Vec<Vec<i16>> = std::iter::from_fn(|| rx.try_recv().ok()).collect();
        assert_eq!(frames.len(), 1, "pre-roll disabled must not prepend frames");
        assert_eq!(lead.load(std::sync::atomic::Ordering::Relaxed), 0);
    }

    #[test]
    fn preroll_buffers_unkeyed_frames_and_flushes_them_ahead_on_keyup() {
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        // 60 ms of pre-roll = 3 frames.
        lane.preroll_ms_cell()
            .store(60, std::sync::atomic::Ordering::Relaxed);
        let (tx, rx) = channel();
        let (unit, lead) = test_dest_with_lead(tx);
        *dest.lock().unwrap() = Some(unit);
        // Push 3 UNKEYED non-silent frames — the speech onset that today would be
        // clipped. They must be retained, NOT sent.
        for _ in 0..3 {
            crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        }
        assert!(
            rx.try_recv().is_err(),
            "unkeyed pre-roll frames must not reach the dest yet"
        );
        // Key up + push one live frame: the 3 buffered frames flush AHEAD of the
        // live frame, and the lane signals a 3-frame lead to the run-loop.
        gate.store(true, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        let frames: Vec<Vec<i16>> = std::iter::from_fn(|| rx.try_recv().ok()).collect();
        assert_eq!(frames.len(), 4, "3 pre-roll + 1 live frame");
        assert_eq!(
            lead.load(std::sync::atomic::Ordering::Relaxed),
            3,
            "lane must signal a 3-frame pre-roll lead"
        );
        // The flushed pre-roll carries the buffered (non-silent) onset.
        assert!(
            frames.iter().all(|f| f.len() == 160 && !is_silent(f)),
            "flushed frames must be the buffered speech onset"
        );
    }

    #[test]
    fn preroll_ring_caps_at_the_configured_length() {
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        // 40 ms = 2 frames of pre-roll, but push 6 unkeyed frames: only the
        // newest 2 may be retained (bounded ring).
        lane.preroll_ms_cell()
            .store(40, std::sync::atomic::Ordering::Relaxed);
        let (tx, rx) = channel();
        let (unit, lead) = test_dest_with_lead(tx);
        *dest.lock().unwrap() = Some(unit);
        for _ in 0..6 {
            crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        }
        gate.store(true, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        let frames: Vec<Vec<i16>> = std::iter::from_fn(|| rx.try_recv().ok()).collect();
        assert_eq!(frames.len(), 3, "2 capped pre-roll + 1 live frame");
        assert_eq!(lead.load(std::sync::atomic::Ordering::Relaxed), 2);
    }

    #[test]
    fn preroll_resets_lead_and_ring_after_unkey() {
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        lane.preroll_ms_cell()
            .store(40, std::sync::atomic::Ordering::Relaxed);
        let (tx, rx) = channel();
        let (unit, _lead) = test_dest_with_lead(tx);
        *dest.lock().unwrap() = Some(unit);
        // First over: buffer 2, key, flush.
        for _ in 0..2 {
            crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        }
        gate.store(true, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        while rx.try_recv().is_ok() {}
        // Unkey (no fresh pre-roll captured this gap), then key again with an
        // EMPTY ring → only the live frame flows, no stale pre-roll prepended.
        gate.store(false, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.0_f32; 160], 0.0); // unkeyed: re-buffers 1
        gate.store(true, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5);
        let frames: Vec<Vec<i16>> = std::iter::from_fn(|| rx.try_recv().ok()).collect();
        // One re-buffered unkeyed frame (the single silent frame) + the live one.
        assert_eq!(frames.len(), 2, "fresh over flushes only its own look-back");
    }

    #[test]
    #[allow(clippy::cast_precision_loss)]
    fn mic_lane_applies_calibrated_notch_when_profile_set() {
        use crate::{MicProfile, NotchSpec};
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let profile = MicProfile {
            highpass_hz: 90.0,
            notches: vec![NotchSpec {
                freq_hz: 450.0,
                q: 20.0,
            }],
            noise_floor_dbfs: -50.0,
            gate_threshold_db: -44.0,
            peak_margin_db: 12.0,
            threshold_dbfs: None,
        };
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(true));
        let profile_cell = Arc::new(Mutex::new(None));
        let profile_gen = Arc::new(std::sync::atomic::AtomicU32::new(0));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::clone(&profile_cell),
            Arc::clone(&profile_gen),
            Arc::new(Mutex::new(None)),
        );
        lane.denoise_flag()
            .store(true, std::sync::atomic::Ordering::Relaxed);
        // Push the profile via the shared cell + generation bump (the router
        // path): the lane rebuilds its NoiseReducer on the next write().
        *profile_cell.lock().unwrap() = Some(profile.clone());
        profile_gen.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let (tx, rx) = channel();
        *dest.lock().unwrap() = Some(test_dest(tx));
        // Drive a 450 Hz tone through several frames; the calibrated notch must
        // attenuate it. Normalize the emitted PCM frames and check the tail peak.
        let tone: Vec<f32> = (0..4000)
            .map(|i| (std::f32::consts::TAU * 450.0 * i as f32 / 8000.0).sin())
            .collect();
        crate::InputSink::write(&mut lane, &tone, 0.5);
        // Normalize the emitted PCM frames in order, then check the tail (the
        // notch needs ~a few hundred samples to settle — the proven
        // denoise::from_profile_notches_the_measured_tone test measures the
        // second half for the same reason).
        let mut decoded: Vec<f32> = Vec::new();
        while let Ok(frame) = rx.try_recv() {
            decoded.extend(frame.into_iter().map(|s| f32::from(s) / 32768.0));
        }
        let tail_peak = decoded[decoded.len() / 2..]
            .iter()
            .fold(0.0_f32, |p, &s| p.max(s.abs()));
        assert!(
            tail_peak < 0.5,
            "calibrated 450 Hz notch should attenuate the tone: {tail_peak}"
        );
    }

    #[test]
    fn router_meters_mic_input_continuously_while_unkeyed() {
        // iax-5c30: the mic INPUT level must be metered continuously, even when
        // the PTT gate is closed (unkeyed), so a consumer's VOX can key from
        // silence. The dedicated `mic_input_dbfs` rises above the floor while
        // unkeyed; `mic_tx_dbfs` (post-DSP, keyed-only) stays floored.
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        let _audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .unwrap();
        // Unkey the lane, then push a loud mic frame.
        router.set_gate(&mic, false);
        controls.push_mic(&[0.5_f32; 160]);
        let input = router.mic_input_dbfs(&mic).expect("mic open");
        let tx = router.mic_tx_dbfs(&mic).expect("mic open");
        assert!(
            input > -60.0,
            "unkeyed input level should rise above the floor: {input}"
        );
        assert!(
            (tx + 60.0).abs() < 1e-3,
            "unkeyed TX level stays floored at -60: {tx}"
        );
    }

    #[test]
    fn router_input_metering_tracks_when_keyed() {
        // KEYED: both the dedicated input meter and the TX meter track.
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        let _audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .unwrap();
        // open_call keys the lane; push a loud frame.
        controls.push_mic(&[0.5_f32; 160]);
        let input = router.mic_input_dbfs(&mic).expect("mic open");
        let tx = router.mic_tx_dbfs(&mic).expect("mic open");
        assert!(input > -60.0, "keyed input level tracks: {input}");
        assert!(tx > -60.0, "keyed TX level tracks: {tx}");
    }

    #[test]
    fn router_input_metering_reflects_input_gain() {
        // The input-gain slider must affect the metered input level (VOX
        // sensitivity rides the gain): tap point is POST-gain.
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        let _audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .unwrap();
        router.set_gate(&mic, false);
        router.set_mic_gain(&mic, 0.1); // attenuate
        controls.push_mic(&[0.5_f32; 160]);
        let quiet = router.mic_input_dbfs(&mic).unwrap();
        router.set_mic_gain(&mic, 2.0); // boost
        controls.push_mic(&[0.5_f32; 160]);
        let loud = router.mic_input_dbfs(&mic).unwrap();
        assert!(
            loud > quiet + 6.0,
            "higher input gain raises the metered input level: quiet={quiet} loud={loud}"
        );
    }

    #[test]
    #[allow(clippy::cast_precision_loss)]
    fn router_tx_spectrum_reflects_a_driven_tone() {
        // iax-2b09: the live-call TX spectrum taps the post-DSP, pre-encode PCM
        // on the mic lane — a 1 kHz tone pushed through the keyed lane must light
        // its log bin, using the SAME analyzer the mic monitor uses.
        use crate::spectrum::{SPECTRUM_BINS, SpectrumAnalyzer};
        use std::f32::consts::TAU;
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        // open_call keys the lane; the dest is bound so dsp_quantize runs.
        let _audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .unwrap();
        let tone: Vec<f32> = (0..(2_048 * 4))
            .map(|i| 0.8 * (TAU * 1_000.0 * i as f32 / 8_000.0).sin())
            .collect();
        controls.push_mic(&tone);
        let mut bins = [0.0_f32; SPECTRUM_BINS];
        let n = router
            .mic_tx_spectrum(&mic, &mut bins)
            .expect("mic lane open");
        assert_eq!(n, SPECTRUM_BINS);
        let bin = SpectrumAnalyzer::new(8_000).bin_of_hz(1_000.0);
        assert!(
            bins[bin] > -30.0,
            "1 kHz TX tone should light its log bin: {}",
            bins[bin]
        );
        // And every FFT of it can be read, the last being those same bins.
        let mut frames = vec![0.0_f32; 64 * SPECTRUM_BINS];
        let (n, next) = router
            .mic_tx_spectrum_frames(&mic, 0, &mut frames)
            .expect("mic lane open");
        assert_eq!((n, next), (25, 25));
        assert_eq!(frames[24 * SPECTRUM_BINS..25 * SPECTRUM_BINS], bins);
        assert_eq!(
            router.output_rx_spectrum_frames(&out, u64::MAX, &mut frames),
            Some((0, 0)),
            "the bus has an analyzer of its own"
        );
        assert_eq!(router.output_spectrum_fft_rate_hz(&out), Some(31.25));
    }

    /// The transmit graph of a call on a mic, with its tone and its reads.
    struct SentGraph {
        router: AudioRouter,
        controls: test_support_router::NullControls,
        mic: MicId,
        _audio: CallAudio,
    }

    impl SentGraph {
        fn new() -> Self {
            let (backend, controls) = test_support_router::NullBackend::with_controls();
            let mut router = AudioRouter::new(Box::new(backend));
            let mic = MicId::new("in:test");
            let audio = router
                .open_call(
                    &mic,
                    &OutputId::new("out:test"),
                    crate::StreamConfig::default(),
                )
                .unwrap();
            Self {
                router,
                controls,
                mic,
                _audio: audio,
            }
        }

        #[allow(clippy::cast_precision_loss)]
        fn say(&self, hz: f32, samples: usize) {
            let tone: Vec<f32> = (0..samples)
                .map(|i| 0.8 * (std::f32::consts::TAU * hz * i as f32 / 8_000.0).sin())
                .collect();
            self.controls.push_mic(&tone);
        }

        /// The bins now.
        fn bins(&self) -> [f32; crate::SPECTRUM_BINS] {
            let mut bins = [0.0; crate::SPECTRUM_BINS];
            self.router.mic_tx_spectrum(&self.mic, &mut bins).unwrap();
            bins
        }

        /// The frames after `cursor`, and the next cursor.
        fn frames(&self, cursor: u64) -> (Vec<Vec<f32>>, u64) {
            let mut out = vec![0.0; crate::SPECTRUM_FRAMES_KEPT * crate::SPECTRUM_BINS];
            let (n, next) = self
                .router
                .mic_tx_spectrum_frames(&self.mic, cursor, &mut out)
                .unwrap();
            let frames = out.chunks(crate::SPECTRUM_BINS).take(n);
            (frames.map(<[f32]>::to_vec).collect(), next)
        }
    }

    fn loudest(bins: &[f32]) -> f32 {
        bins.iter().copied().fold(f32::MIN, f32::max)
    }

    #[test]
    fn an_over_does_not_start_with_the_sound_of_the_last_one() {
        let graph = SentGraph::new();
        graph.say(1_000.0, 2_048 * 2);
        let (_, cursor) = graph.frames(0);
        assert!(loudest(&graph.bins()) > -30.0, "the first over is drawn");

        // Unkeyed, the lane hears the mic and the analyzer gets none of it.
        graph.router.set_gate(&graph.mic, false);
        graph.say(1_000.0, 8_000);
        assert_eq!(graph.frames(cursor), (vec![], cursor));

        // The next over says nothing yet.
        graph.router.set_gate(&graph.mic, true);
        let at_once = loudest(&graph.bins());
        graph.controls.push_mic(&[0.0; 2_048]);
        let (frames, next) = graph.frames(cursor);
        let loud: Vec<f32> = frames.iter().map(|f| loudest(f)).collect();
        assert_eq!(
            (at_once, loud),
            (-120.0, vec![-120.0; 8]),
            "nothing was said in this over"
        );
        // The count goes on, so a reader's cursor still fits, and the lines
        // come as soon after keying as they did.
        assert_eq!(next, cursor + 8);

        // And what is said in it is drawn.
        graph.say(2_000.0, 2_048);
        assert!(loudest(&graph.bins()) > -30.0);
    }

    #[test]
    fn keying_twice_leaves_the_running_over_on_the_graph() {
        let graph = SentGraph::new();
        graph.say(1_000.0, 2_048 * 2);
        let before = graph.bins();
        graph.router.set_gate(&graph.mic, true);
        assert_eq!(graph.bins(), before);
    }

    #[test]
    fn the_preroll_an_over_starts_with_stays_on_the_graph() {
        // With a look-back the analyzer hears the mic while unkeyed too, and
        // the start of a word that VOX sends late is part of the over.
        let graph = SentGraph::new();
        graph.router.set_gate(&graph.mic, false);
        graph.router.set_mic_preroll_ms(&graph.mic, 250);
        graph.say(1_000.0, 2_048 * 2);
        let before = graph.bins();
        assert!(loudest(&before) > -30.0);
        graph.router.set_gate(&graph.mic, true);
        assert_eq!(graph.bins(), before);
    }

    #[test]
    fn router_tx_spectrum_is_none_for_unopened_mic() {
        // iax-2b09: an unopened mic has no lane, hence no spectrum.
        let router = AudioRouter::new(Box::new(NullBackend::new()));
        let mut bins = [0.0_f32; crate::spectrum::SPECTRUM_BINS];
        assert!(
            router
                .mic_tx_spectrum(&MicId::new("nope"), &mut bins)
                .is_none()
        );
        assert!(
            router
                .mic_tx_spectrum_frames(&MicId::new("nope"), 0, &mut bins)
                .is_none()
        );
    }

    #[test]
    #[allow(clippy::cast_precision_loss)]
    fn router_rx_spectrum_reflects_decoded_audio() {
        // iax-2b09: the live-call RX spectrum taps the post-mix decoded PCM on
        // the output bus. Drive a steady PCM level through the bus mixer and
        // confirm the spectrum rises off the floor.
        use crate::mixer::Mixer;
        use crate::spectrum::SPECTRUM_BINS;
        use std::f32::consts::TAU;
        use std::sync::mpsc::channel;
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel();
        mixer.lock().unwrap().add_call(rx);
        let bus = OutputBus::new(Arc::clone(&mixer), 8_000);
        let rx_spectrum = bus.rx_spectrum();
        let mut bus = bus;
        // Feed several full FFT windows worth of a 1 kHz tone as PCM frames.
        for _ in 0..=((2_048 * 4) / 160) {
            #[allow(clippy::cast_possible_truncation)]
            let frame: Vec<i16> = (0..160)
                .map(|i| (0.8 * 32_767.0 * (TAU * 1_000.0 * i as f32 / 8_000.0).sin()) as i16)
                .collect();
            tx.send(RxFrame::from(frame)).unwrap();
            let mut out = [0.0_f32; 160];
            let _ = crate::OutputSource::read(&mut bus, &mut out);
        }
        let mut bins = [0.0_f32; SPECTRUM_BINS];
        let n = rx_spectrum.lock().unwrap().copy_into(&mut bins);
        assert_eq!(n, SPECTRUM_BINS);
        let loudest = bins.iter().copied().fold(f32::MIN, f32::max);
        assert!(
            loudest > -30.0,
            "decoded RX tone should light the spectrum off the floor: {loudest}"
        );
    }

    #[test]
    fn router_rx_spectrum_is_none_for_unopened_bus() {
        // iax-2b09: an unopened bus has no spectrum.
        let router = AudioRouter::new(Box::new(NullBackend::new()));
        let mut bins = [0.0_f32; crate::spectrum::SPECTRUM_BINS];
        assert!(
            router
                .output_rx_spectrum(&OutputId::new("nope"), &mut bins)
                .is_none()
        );
        assert!(
            router
                .output_rx_spectrum_frames(&OutputId::new("nope"), 0, &mut bins)
                .is_none()
        );
        assert!(
            router
                .output_spectrum_fft_rate_hz(&OutputId::new("nope"))
                .is_none()
        );
    }

    #[test]
    fn router_clamps_vox_preroll_ms_to_the_max() {
        // iax-2733: the control side clamps pre-roll to [0, MAX_PREROLL_MS]; the
        // ring is sized to the max, so an out-of-range request saturates.
        let backend: Box<dyn crate::AudioBackend> = Box::new(NullBackend::new());
        let mut router = AudioRouter::new(backend);
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        let _audio = router
            .open_call(&mic, &out, crate::StreamConfig::default())
            .unwrap();
        router.set_mic_preroll_ms(&mic, 1_000); // way over the cap
        assert_eq!(router.mic_preroll_ms(&mic), Some(MAX_PREROLL_MS));
        router.set_mic_preroll_ms(&mic, 100);
        assert_eq!(router.mic_preroll_ms(&mic), Some(100));
        router.set_mic_preroll_ms(&mic, 0); // disabled
        assert_eq!(router.mic_preroll_ms(&mic), Some(0));
    }

    #[test]
    fn mic_lane_drops_partial_tail_on_unkey() {
        // Mirrors audio_bridge::mic_sink_drops_partial_tail_on_unkey.
        use std::sync::mpsc::channel;
        use std::sync::{Arc, Mutex};
        let dest = Arc::new(Mutex::new(None));
        let gate = Arc::new(std::sync::atomic::AtomicBool::new(true));
        let mut lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(std::sync::atomic::AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        let (tx, rx) = channel();
        *dest.lock().unwrap() = Some(test_dest(tx));
        crate::InputSink::write(&mut lane, &[0.5_f32; 100], 0.5); // partial
        gate.store(false, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.5_f32; 100], 0.5); // unkey clears tail
        gate.store(true, std::sync::atomic::Ordering::Relaxed);
        crate::InputSink::write(&mut lane, &[0.5_f32; 160], 0.5); // fresh key
        assert_eq!(rx.recv().unwrap().len(), 160);
        assert!(rx.try_recv().is_err(), "stale tail must be gone");
    }

    #[test]
    fn seize_inject_replaces_mic_audio_on_tx() {
        // A keyed mic lane that is fed silence by the capture callback, but has a
        // Seize announcement queued, emits the ANNOUNCEMENT on TX, not the mic.
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let mic = MicId::new("in:test");
        let audio = router
            .open_call(
                &mic,
                &OutputId::new("out:test"),
                crate::StreamConfig::default(),
            )
            .unwrap();
        // 320 samples of full-scale tone as the announcement (2 frames).
        let pcm: std::sync::Arc<[i16]> = (0..320).map(|_| 20_000_i16).collect::<Vec<_>>().into();
        let handle = router
            .play_into_mic(
                &mic,
                std::sync::Arc::clone(&pcm),
                crate::AnnouncePolicy::Seize,
            )
            .expect("mic is open");
        // Drive two capture callbacks of SILENCE; the lane should emit the tone.
        controls.push_mic(&[0.0_f32; 160]);
        controls.push_mic(&[0.0_f32; 160]);
        let frame = audio.tx_frames.recv().unwrap();
        assert_eq!(frame.len(), 160);
        // The first PCM sample has a large magnitude — it's the tone, not the
        // silence the mic captured.
        let decoded = frame[0];
        assert!(
            decoded.abs() > 8_000,
            "announcement audio on TX, got {decoded}"
        );
        // After both frames drain, the handle reports done.
        let _ = audio.tx_frames.recv().unwrap();
        controls.push_mic(&[0.0_f32; 160]);
        assert!(handle.is_done(), "handle done once PCM exhausted");
    }

    #[test]
    fn mixunder_sums_announcement_over_live_mic() {
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let mic = MicId::new("in:test");
        let audio = router
            .open_call(
                &mic,
                &OutputId::new("out:test"),
                crate::StreamConfig::default(),
            )
            .unwrap();
        // Announcement at -6 dB (~0.5 linear) of half-scale → ~0.25 added.
        let pcm: std::sync::Arc<[i16]> = (0..160).map(|_| 16_384_i16).collect::<Vec<_>>().into();
        let h = router
            .play_into_mic(&mic, pcm, crate::AnnouncePolicy::MixUnder { gain_db: -6.0 })
            .unwrap();
        // Live mic carries a steady 0.25 level.
        controls.push_mic(&[0.25_f32; 160]);
        let frame = audio.tx_frames.recv().unwrap();
        let summed = f32::from(frame[0]) / 32768.0;
        // Sum is louder than the live-only 0.25 (announcement added on top).
        assert!(summed > 0.30, "mixunder adds to live audio, got {summed}");
        assert!(
            h.is_done(),
            "single-frame announcement marks the handle done once consumed"
        );
    }

    #[test]
    fn play_into_bus_mixes_a_finite_announcement() {
        let backend: Box<dyn crate::AudioBackend> =
            Box::new(test_support_router::NullBackend::new());
        let mut router = AudioRouter::new(backend);
        let out = OutputId::new("out:test");
        // Open the bus via a monitor call.
        let _c = router
            .open_monitor_call(&out, crate::StreamConfig::default())
            .unwrap();
        let pcm: std::sync::Arc<[i16]> = vec![16_000_i16; 160].into();
        let h = router.play_into_bus(&out, pcm, 8_000).expect("bus open");
        assert!(!h.is_done());
        assert_eq!(
            router.bus_call_count(&out),
            2,
            "monitor lane + announcement lane"
        );
    }

    #[test]
    fn cancel_stops_injection_early() {
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let mic = MicId::new("in:test");
        let _audio = router
            .open_call(
                &mic,
                &OutputId::new("out:test"),
                crate::StreamConfig::default(),
            )
            .unwrap();
        let pcm: std::sync::Arc<[i16]> = vec![10_000_i16; 1600].into(); // 10 frames
        let h = router
            .play_into_mic(&mic, pcm, crate::AnnouncePolicy::Seize)
            .unwrap();
        h.cancel();
        controls.push_mic(&[0.0_f32; 160]); // first callback observes cancel
        assert!(h.is_done(), "cancel marks done on next callback");
    }

    // ---- Recording taps (heard / sent) --------------------------------------

    /// The same f32 -> i16 rounding the mic lane and the heard tap use.
    #[allow(clippy::cast_possible_truncation)]
    fn quantised(samples: &[f32]) -> Vec<i16> {
        samples
            .iter()
            .map(|&s| (s.clamp(-1.0, 1.0) * 32767.0) as i16)
            .collect()
    }

    fn drain<T>(rx: &std::sync::mpsc::Receiver<T>) -> Vec<T> {
        std::iter::from_fn(|| rx.try_recv().ok()).collect()
    }

    fn tapped_lane(preroll_ms: u32) -> (MicLane, MicDest, Arc<AtomicBool>) {
        let dest: MicDest = Arc::new(Mutex::new(None));
        let gate = Arc::new(AtomicBool::new(false));
        let lane = MicLane::new(
            8_000,
            Arc::clone(&dest),
            Arc::clone(&gate),
            Arc::new(Mutex::new(None)),
            Arc::new(AtomicU32::new(0)),
            Arc::new(Mutex::new(None)),
        );
        lane.preroll_ms_cell().store(preroll_ms, Ordering::Relaxed);
        (lane, dest, gate)
    }

    /// 20 ms of a ramp, so every frame's bytes differ from its neighbours'.
    fn ramp_frame(k: usize) -> Vec<f32> {
        #[allow(clippy::cast_precision_loss)]
        (0..160)
            .map(|i| ((k * 160 + i) % 400) as f32 / 1000.0 - 0.2)
            .collect()
    }

    #[test]
    fn heard_tap_copies_exactly_what_the_device_is_fed() {
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel();
        mixer.lock().unwrap().add_call(rx);
        let mut bus = OutputBus::new(Arc::clone(&mixer), 8_000);
        bus.rx_gain().store(2.0_f32.to_bits(), Ordering::Relaxed);
        let frame: Vec<i16> = (0..160).map(|i| (i * 97 % 4000) as i16 - 2000).collect();
        tx.send(RxFrame::from(frame)).unwrap();
        let (tap, heard) = astar_record::tap::tap_channel(4);
        bus.record_tap().set(Some(tap));

        // Twice the frame, so the bus underruns and zeroes a tail.
        let mut out = [0.5_f32; 320];
        let n = crate::OutputSource::read(&mut bus, &mut out);
        assert!(
            n > 0 && n < out.len(),
            "a real frame and a zeroed tail: n={n}"
        );

        // Only the `n` samples the device is fed: the zeroed tail is the
        // output path's request headroom, never played, and recording it
        // put a beat into EchoLink recordings (astar-rec-echolink-beat).
        let chunks = drain(&heard);
        assert_eq!(chunks.len(), 1);
        assert_eq!(chunks[0].rate, 8_000);
        assert_eq!(chunks[0].samples, quantised(&out[..n]));
        assert!(chunks[0].samples.iter().any(|&s| s != 0));

        // A dry read feeds the device nothing, so it offers nothing.
        let mut out = [0.5_f32; 320];
        assert_eq!(crate::OutputSource::read(&mut bus, &mut out), 0);
        assert!(drain(&heard).is_empty(), "a dry read offers nothing");
    }

    #[test]
    fn only_a_bus_carrying_a_call_offers_to_the_heard_tap() {
        let (tap, heard) = astar_record::tap::tap_channel(16);
        // Bus A carries a call; bus B is open with nothing on it.
        let mixer_a = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel();
        let call = mixer_a.lock().unwrap().add_call(rx);
        let mut a = OutputBus::new(Arc::clone(&mixer_a), 8_000);
        let mut b = OutputBus::new(Arc::new(Mutex::new(Mixer::new())), 8_000);
        a.record_tap().set(Some(tap.clone()));
        b.record_tap().set(Some(tap));
        for tick in 0..5_i16 {
            let frame: Vec<i16> = (0..160_i16).map(|i| (i * 31 + tick * 7) % 900).collect();
            tx.send(RxFrame::from(frame)).unwrap();
            let mut out_a = [0.0_f32; 160];
            let mut out_b = [0.0_f32; 160];
            crate::OutputSource::read(&mut a, &mut out_a);
            crate::OutputSource::read(&mut b, &mut out_b);
            let chunks = drain(&heard);
            assert_eq!(chunks.len(), 1, "one stream per tick (tick {tick})");
            assert_eq!(chunks[0].samples, quantised(&out_a), "bus A's samples");
        }
        // Once the call is gone, bus A falls quiet too.
        mixer_a.lock().unwrap().remove_call(call);
        let mut out = [0.0_f32; 160];
        crate::OutputSource::read(&mut a, &mut out);
        crate::OutputSource::read(&mut b, &mut out);
        assert!(drain(&heard).is_empty(), "no call, no offer");
    }

    #[test]
    fn sent_tap_copies_live_and_preroll_frames() {
        let (mut lane, dest, gate) = tapped_lane(60);
        let (tx, call) = channel();
        *dest.lock().unwrap() = Some(test_dest(tx));
        let (tap, sent) = astar_record::tap::tap_channel(16);
        lane.record_tap().set(Some(tap));

        // 100 ms unkeyed: the ring keeps the newest 3 frames.
        for k in 0..5 {
            crate::InputSink::write(&mut lane, &ramp_frame(k), 0.0);
        }
        assert!(drain(&sent).is_empty(), "nothing is sent while unkeyed");
        gate.store(true, Ordering::Relaxed);
        for k in 5..7 {
            crate::InputSink::write(&mut lane, &ramp_frame(k), 0.0);
        }

        let to_call = drain(&call);
        let tapped = drain(&sent);
        assert_eq!(to_call.len(), 5, "3 pre-roll frames then 2 live frames");
        assert_eq!(
            tapped.iter().map(|c| c.samples.clone()).collect::<Vec<_>>(),
            to_call,
            "the tap is byte-identical to the call, in the same order"
        );
        assert!(tapped.iter().all(|c| c.rate == 8_000));
        // The pre-roll really is frames 2..5 and the live ones 5..7.
        for (i, k) in (2..7).enumerate() {
            assert_eq!(to_call[i], quantised(&ramp_frame(k)), "frame {k}");
        }
    }

    #[test]
    fn sent_tap_delivers_nothing_while_unkeyed() {
        for preroll_ms in [0, 60] {
            let (mut lane, dest, _gate) = tapped_lane(preroll_ms);
            let (tx, call) = channel();
            *dest.lock().unwrap() = Some(test_dest(tx));
            let (tap, sent) = astar_record::tap::tap_channel(16);
            lane.record_tap().set(Some(tap));
            for k in 0..10 {
                crate::InputSink::write(&mut lane, &ramp_frame(k), 0.0);
            }
            assert_eq!(drain(&call), [] as [std::vec::Vec<i16>; 0]);
            assert!(drain(&sent).is_empty(), "preroll {preroll_ms} ms");
        }
    }

    /// Run `reads` on a thread of its own and hand back its result. A tap
    /// that makes the audio thread wait would hang the reads, so the test
    /// gives up on them after two minutes rather than hanging CI. The limit is
    /// that long because on a very busy Mac the slowest of these tests, which
    /// calls this twice, took 15 s with nothing wrong.
    fn finish_reads<T: Send + 'static>(reads: impl FnOnce() -> T + Send + 'static) -> T {
        use std::sync::mpsc::RecvTimeoutError;
        const HANG_LIMIT: std::time::Duration = std::time::Duration::from_secs(120);
        let (done_tx, done_rx) = channel();
        std::thread::spawn(move || {
            let _ = done_tx.send(reads());
        });
        match done_rx.recv_timeout(HANG_LIMIT) {
            Ok(result) => result,
            Err(RecvTimeoutError::Timeout) => {
                panic!("the reads did not finish in two minutes (a tap blocked the audio thread)")
            }
            Err(RecvTimeoutError::Disconnected) => {
                panic!("the reading thread panicked; its own message is above")
            }
        }
    }

    /// Make `calls` reads of `tapped_bus`, whose tap is in trouble, and check
    /// that they all finish and that the median one is hardly slower than the
    /// median read of a bus with no tap.
    fn assert_reads_hardly_slower(
        mut tapped_bus: OutputBus,
        tapped_call: std::sync::mpsc::Sender<RxFrame>,
        calls: usize,
    ) {
        use std::time::{Duration, Instant};
        // How much slower the median read may be with the tap than without one.
        // This catches a wait longer than the margin on every read, or on most
        // of them. A shorter wait goes unseen, even on every read. So does a
        // rare stall (say one read in 100): the check judges the middle read
        // because a busy machine often holds up the slowest one by tens of
        // milliseconds, tap or no tap. With a full tap, in a debug build on a
        // busy Mac, the two medians were about 0.58 ms each and 4 to 8 µs apart.
        const MARGIN: Duration = Duration::from_millis(1);
        fn timed(bus: &mut OutputBus, out: &mut [f32]) -> Duration {
            let t = Instant::now();
            crate::OutputSource::read(bus, out);
            t.elapsed()
        }
        fn median(mut times: Vec<Duration>) -> Duration {
            times.sort_unstable();
            times[times.len() / 2]
        }
        let (plain, tapped) = finish_reads(move || {
            // Each bus carries a call with audio queued: only a bus feeding
            // its device something offers.
            let (mut plain_bus, plain_call) = busy_bus(0);
            let mut out = [0.0_f32; 512];
            let (mut plain, mut tapped) = (Vec::new(), Vec::new());
            // The two kinds of read take turns, so both see the same noise.
            for _ in 0..calls {
                let _ = plain_call.send(RxFrame::from(vec![1_000_i16; 512]));
                let _ = tapped_call.send(RxFrame::from(vec![1_000_i16; 512]));
                plain.push(timed(&mut plain_bus, &mut out));
                tapped.push(timed(&mut tapped_bus, &mut out));
            }
            (median(plain), median(tapped))
        });
        assert!(
            tapped <= plain + MARGIN,
            "median read with the tap {tapped:?}, without one {plain:?}"
        );
    }

    #[test]
    fn a_full_tap_never_delays_the_audio_thread() {
        const CALLS: usize = 1_000;
        let (bus, call) = busy_bus(0);
        let (tap, _never_drained) = astar_record::tap::tap_channel(1);
        let dropped = tap.dropped_counter();
        bus.record_tap().set(Some(tap));
        assert_reads_hardly_slower(bus, call, CALLS);
        assert_eq!(
            dropped.load(Ordering::Relaxed),
            CALLS as u64 - 1,
            "the full tap drops and counts"
        );
    }

    #[test]
    fn a_busy_tap_slot_never_delays_the_audio_thread() {
        const CALLS: usize = 1_000;
        for who in [HeardConsumer::Record, HeardConsumer::Sstv] {
            let (bus, call) = busy_bus(0);
            let (tap, _heard) = astar_record::tap::tap_channel(1);
            let slot = bus.heard_tap(who);
            slot.set(Some(tap));
            let contended = slot.contended_counter();

            // Another thread holds the slot's lock: `try_offer_from` runs its
            // closure with the lock held, and this closure waits to be let go.
            // If the test fails, unwinding drops `release`, which ends that
            // wait too, so the holder never outlives the test's interest.
            let (locked_tx, locked) = channel();
            let (release, released) = channel::<()>();
            let held = slot.clone();
            let holder = std::thread::spawn(move || {
                held.try_offer_from(|_| {
                    let _ = locked_tx.send(());
                    let _ = released.recv();
                    None
                });
            });
            locked.recv().expect("the holder has the lock");

            assert_reads_hardly_slower(bus, call, CALLS);
            assert_eq!(
                contended.load(Ordering::Relaxed),
                CALLS as u64,
                "{who:?}: every read found the lock busy and moved on"
            );
            drop(release);
            holder.join().expect("the holder finished");
        }
    }

    /// A bus carrying a call with `frames` frames of distinct audio queued.
    fn busy_bus(frames: usize) -> (OutputBus, std::sync::mpsc::Sender<RxFrame>) {
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (tx, rx) = channel::<RxFrame>();
        mixer.lock().unwrap().add_call(rx);
        for k in 0..frames {
            #[allow(clippy::cast_possible_truncation, clippy::cast_possible_wrap)]
            let frame: Vec<i16> = (0..160)
                .map(|i| ((k * 160 + i) % 900) as i16 - 450)
                .collect();
            tx.send(RxFrame::from(frame)).unwrap();
        }
        (OutputBus::new(mixer, 8_000), tx)
    }

    #[test]
    fn heard_taps_fan_out_to_record_and_sstv() {
        let (mut bus, _call) = busy_bus(7);
        let (record_tap, record) = astar_record::tap::tap_channel(16);
        let (sstv_tap, sstv) = astar_record::tap::tap_channel(16);
        let (monitor_tap, monitor) = astar_record::tap::tap_channel(16);
        bus.heard_tap(HeardConsumer::Record).set(Some(record_tap));
        bus.heard_tap(HeardConsumer::Sstv).set(Some(sstv_tap));
        bus.heard_tap(HeardConsumer::Monitor).set(Some(monitor_tap));
        let mut fed = Vec::new();
        for _ in 0..5 {
            let mut out = [0.0_f32; 160];
            let n = crate::OutputSource::read(&mut bus, &mut out);
            assert_eq!(n, 160);
            fed.push(quantised(&out[..n]));
        }
        let recorded = drain(&record);
        let decoded = drain(&sstv);
        assert_eq!(recorded.len(), 5);
        assert_eq!(recorded, decoded, "both consumers hear the same chunks");
        assert_eq!(recorded, drain(&monitor), "and so does the monitor");
        assert_eq!(
            recorded
                .iter()
                .map(|c| c.samples.clone())
                .collect::<Vec<_>>(),
            fed,
            "and they are what the device was fed"
        );
        assert_eq!(
            bus.chunks_built, 5,
            "one chunk built per read, not per slot"
        );

        // The monitor's slot is its own: clearing it leaves the others
        // hearing, and clearing them leaves it hearing.
        bus.heard_tap(HeardConsumer::Monitor).set(None);
        let mut out = [0.0_f32; 160];
        assert_eq!(crate::OutputSource::read(&mut bus, &mut out), 160);
        assert_eq!(drain(&record).len(), 1);
        assert_eq!(drain(&sstv).len(), 1);
        assert!(drain(&monitor).is_empty(), "the monitor was cleared");
        let (monitor_tap, monitor) = astar_record::tap::tap_channel(16);
        bus.heard_tap(HeardConsumer::Monitor).set(Some(monitor_tap));
        bus.heard_tap(HeardConsumer::Record).set(None);
        bus.heard_tap(HeardConsumer::Sstv).set(None);
        assert_eq!(crate::OutputSource::read(&mut bus, &mut out), 160);
        assert_eq!(drain(&record), []);
        assert_eq!(drain(&sstv), []);
        assert_eq!(drain(&monitor).len(), 1, "the monitor alone still hears");
    }

    #[test]
    fn no_sstv_tap_builds_nothing_extra() {
        let (mut bus, _call) = busy_bus(8);
        let mut out = [0.0_f32; 160];
        // No tap at all: nothing is built.
        for _ in 0..3 {
            crate::OutputSource::read(&mut bus, &mut out);
        }
        assert_eq!(bus.chunks_built, 0, "no tap, no chunk");
        // Only the recorder: one chunk per read, and it is the recorder's.
        let (record_tap, record) = astar_record::tap::tap_channel(16);
        bus.record_tap().set(Some(record_tap));
        for _ in 0..5 {
            crate::OutputSource::read(&mut bus, &mut out);
        }
        assert_eq!(bus.chunks_built, 5, "one chunk per read");
        assert_eq!(drain(&record).len(), 5);
        assert!(!bus.heard_tap(HeardConsumer::Sstv).is_set());
    }

    #[test]
    fn a_full_sstv_tap_never_delays_or_starves_the_record_tap() {
        const CALLS: usize = 1_000;
        let (recorded, record_dropped, sstv_dropped) = finish_reads(|| {
            let (mut bus, call) = busy_bus(0);
            // SSTV: capacity 1 and never drained, so it is full after the
            // first chunk.
            let (sstv_tap, _never_drained) = astar_record::tap::tap_channel(1);
            let sstv_dropped = sstv_tap.dropped_counter();
            bus.heard_tap(HeardConsumer::Sstv).set(Some(sstv_tap));
            // The recorder: drained after every read.
            let (record_tap, record) = astar_record::tap::tap_channel(4);
            let record_dropped = record_tap.dropped_counter();
            bus.record_tap().set(Some(record_tap));
            let mut out = [0.0_f32; 512];
            let mut recorded = 0_usize;
            for _ in 0..CALLS {
                let _ = call.send(RxFrame::from(vec![1_000_i16; 512]));
                crate::OutputSource::read(&mut bus, &mut out);
                recorded += std::iter::from_fn(|| record.try_recv().ok()).count();
            }
            (
                recorded,
                record_dropped.load(Ordering::Relaxed),
                sstv_dropped.load(Ordering::Relaxed),
            )
        });
        assert_eq!(recorded, CALLS, "every read reached the recorder");
        assert_eq!(record_dropped, 0, "the recorder lost nothing");
        assert_eq!(
            sstv_dropped,
            CALLS as u64 - 1,
            "the full SSTV tap drops and counts"
        );
    }

    #[test]
    fn the_router_fans_heard_out_and_set_record_taps_leaves_sstv_alone() {
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let (sstv_tap, sstv) = astar_record::tap::tap_channel(16);
        // Set before the bus opens: the bus picks it up when it does.
        router.set_heard_tap(HeardConsumer::Sstv, Some(sstv_tap));
        let (call, _, _) = router
            .open_monitor_call(&OutputId::new("out:test"), crate::StreamConfig::default())
            .expect("bus opens");
        let rx_audio = || {
            call.rx_frames
                .send(RxFrame::from(vec![1_000_i16; 160]))
                .unwrap();
        };
        let (record_tap, record) = astar_record::tap::tap_channel(16);
        router.set_record_taps(Some(record_tap), None);
        rx_audio();
        controls.pull_output(160);
        assert_eq!(drain(&record).len(), 1, "the recorder hears");
        assert_eq!(drain(&sstv).len(), 1, "SSTV hears");

        // Stopping a recording leaves SSTV listening.
        router.set_record_taps(None, None);
        rx_audio();
        controls.pull_output(160);
        assert_eq!(drain(&record).len(), 0, "the recording stopped");
        assert_eq!(drain(&sstv).len(), 1, "SSTV still hears");

        // And clearing SSTV stops it.
        router.set_heard_tap(HeardConsumer::Sstv, None);
        rx_audio();
        controls.pull_output(160);
        assert_eq!(drain(&sstv).len(), 0, "SSTV cleared");
    }

    #[test]
    fn a_sent_tap_reaches_a_mic_lane_opened_after_it_was_set() {
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let (tap, sent) = astar_record::tap::tap_channel(16);
        router.set_record_taps(None, Some(tap));
        // open_call opens the mic lane now, and keys its gate.
        let call = router
            .open_call(
                &MicId::new("in:test"),
                &OutputId::new("out:test"),
                crate::StreamConfig::default(),
            )
            .expect("router opens streams");

        controls.push_mic(&[0.25_f32; 320]);
        let to_call = drain(&call.tx_frames);
        let tapped = drain(&sent);
        assert_eq!(to_call.len(), 2, "two 20 ms frames reach the call");
        assert_eq!(
            tapped.iter().map(|c| c.samples.clone()).collect::<Vec<_>>(),
            to_call
        );
        assert!(tapped.iter().all(|c| c.rate == 8_000));
    }

    #[test]
    fn taps_reach_buses_opened_after_they_were_set() {
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        let (tap, heard) = astar_record::tap::tap_channel(4);
        router.set_record_taps(Some(tap), None);
        let (call, _, _) = router
            .open_monitor_call(&OutputId::new("out:test"), crate::StreamConfig::default())
            .expect("bus opens");
        call.rx_frames
            .send(RxFrame::from(vec![1_000_i16; 512]))
            .unwrap();

        let out = controls.pull_output(512);
        assert_eq!(out.len(), 512);
        let chunks = drain(&heard);
        assert_eq!(chunks.len(), 1);
        assert_eq!(chunks[0].rate, 8_000);
        assert_eq!(chunks[0].samples.len(), 512);
    }

    #[test]
    fn clearing_the_taps_stops_delivery() {
        let (backend, controls) = test_support_router::NullBackend::with_controls();
        let mut router = AudioRouter::new(Box::new(backend));
        // Opened BEFORE the taps are set: set_record_taps reaches open slots.
        let call = router
            .open_call(
                &MicId::new("in:test"),
                &OutputId::new("out:test"),
                crate::StreamConfig::default(),
            )
            .expect("router opens streams");
        let (heard_tap, heard) = astar_record::tap::tap_channel(16);
        let rx_audio = || {
            call.rx_frames
                .send(RxFrame::from(vec![1_000_i16; 160]))
                .unwrap();
        };
        let (sent_tap, sent) = astar_record::tap::tap_channel(16);
        router.set_record_taps(Some(heard_tap), Some(sent_tap));

        rx_audio();
        controls.pull_output(160);
        controls.push_mic(&[0.25_f32; 160]);
        assert_eq!(drain(&heard).len(), 1, "heard while set");
        assert_eq!(drain(&sent).len(), 1, "sent while set");

        router.set_record_taps(None, None);
        rx_audio();
        controls.pull_output(160);
        controls.push_mic(&[0.25_f32; 160]);
        assert!(drain(&heard).is_empty(), "no heard after clearing");
        assert!(drain(&sent).is_empty(), "no sent after clearing");
    }

    /// Records the order streams open in, and can be told to refuse the
    /// output open, so `open_call`'s ordering and its failure cleanup are
    /// pinned without a sound card.
    struct OrderBackend {
        opened: OpenLog,
        fail_output: bool,
        /// One failure cell per stream opened, in open order, so a test can
        /// make a stream report that it stopped for good.
        failures: Arc<Mutex<Vec<FailureCell>>>,
    }

    type FailureCell = Arc<Mutex<Option<String>>>;
    /// The order streams opened in ("input" / "output").
    type OpenLog = Arc<Mutex<Vec<&'static str>>>;

    impl OrderBackend {
        fn handle(&self) -> Box<dyn StreamHandle> {
            let failure = FailureCell::default();
            self.failures.lock().unwrap().push(Arc::clone(&failure));
            Box::new(FlagHandle { failure })
        }
    }

    impl crate::AudioBackend for OrderBackend {
        fn devices(&self) -> Result<Vec<crate::DeviceInfo>, AudioError> {
            let dev = |dir, tag: &str| crate::DeviceInfo {
                id: crate::DeviceId::new(tag.to_string()),
                name: tag.to_string(),
                direction: dir,
                channels: 1,
                native_sample_rates: vec![8_000],
            };
            Ok(vec![
                dev(Direction::Input, "in:test"),
                dev(Direction::Output, "out:test"),
            ])
        }
        fn default_input(&self) -> Option<crate::DeviceInfo> {
            None
        }
        fn default_output(&self) -> Option<crate::DeviceInfo> {
            None
        }
        fn open_input(
            &self,
            _d: &crate::DeviceInfo,
            _c: StreamConfig,
            _sink: Box<dyn InputSink>,
            _overruns: Arc<AtomicU64>,
        ) -> Result<Box<dyn StreamHandle>, AudioError> {
            self.opened.lock().unwrap().push("input");
            Ok(self.handle())
        }
        fn open_output(
            &self,
            _d: &crate::DeviceInfo,
            _c: StreamConfig,
            _s: Box<dyn OutputSource>,
        ) -> Result<Box<dyn StreamHandle>, AudioError> {
            if self.fail_output {
                return Err(AudioError::BuildStream("refused by the test".into()));
            }
            self.opened.lock().unwrap().push("output");
            Ok(self.handle())
        }
    }

    /// A no-op stream handle whose failure the test can set.
    struct FlagHandle {
        failure: FailureCell,
    }

    impl StreamHandle for FlagHandle {
        fn stop(self: Box<Self>) {}
        fn pause(&self) -> Result<(), AudioError> {
            Ok(())
        }
        fn resume(&self) -> Result<(), AudioError> {
            Ok(())
        }
        fn failure(&self) -> Option<String> {
            self.failure.lock().unwrap().clone()
        }
    }

    fn order_router(fail_output: bool) -> (AudioRouter, OpenLog, Arc<Mutex<Vec<FailureCell>>>) {
        let opened = Arc::new(Mutex::new(Vec::new()));
        let failures = Arc::new(Mutex::new(Vec::new()));
        let router = AudioRouter::new(Box::new(OrderBackend {
            opened: Arc::clone(&opened),
            fail_output,
            failures: Arc::clone(&failures),
        }));
        (router, opened, failures)
    }

    #[test]
    fn open_call_opens_the_mic_before_the_speaker() {
        // A Bluetooth headset switches to hands-free (16 kHz mono) when its
        // mic opens. A speaker stream opened before that is built at the old
        // rate and stops for good, so the mic has to come first.
        let (mut router, opened, _) = order_router(false);
        let _audio = router
            .open_call(
                &MicId::new("in:test"),
                &OutputId::new("out:test"),
                StreamConfig::default(),
            )
            .expect("both streams open");
        assert_eq!(*opened.lock().unwrap(), vec!["input", "output"]);
    }

    #[test]
    fn open_call_closes_the_mic_it_opened_when_the_speaker_fails() {
        // The mic now opens first. If the speaker then refuses, the lane this
        // call created must not be left behind holding the device open.
        let (mut router, _, _) = order_router(true);
        let result = router.open_call(
            &MicId::new("in:test"),
            &OutputId::new("out:test"),
            StreamConfig::default(),
        );
        assert!(matches!(result, Err(AudioError::BuildStream(_))));
        assert_eq!(router.mic_count(), 0);
        assert_eq!(router.output_count(), 0);
    }

    #[test]
    fn a_speaker_that_stopped_for_good_is_reported_by_device_name() {
        let (mut router, _, failures) = order_router(false);
        let _audio = router
            .open_call(
                &MicId::new("in:test"),
                &OutputId::new("out:test"),
                StreamConfig::default(),
            )
            .expect("both streams open");
        assert_eq!(router.stopped_output(), None);
        assert_eq!(router.stopped_mic(), None);

        // Opened mic first, speaker second.
        *failures.lock().unwrap()[1].lock().unwrap() = Some("stream build failed: gone".into());
        assert_eq!(
            router.stopped_output(),
            Some(StoppedDevice {
                name: "out:test".into(),
                reason: "stream build failed: gone".into(),
            })
        );
        assert_eq!(router.stopped_mic(), None);
    }

    #[test]
    fn a_mic_that_stopped_for_good_is_reported_by_device_name() {
        let (mut router, _, failures) = order_router(false);
        let _audio = router
            .open_call(
                &MicId::new("in:test"),
                &OutputId::new("out:test"),
                StreamConfig::default(),
            )
            .expect("both streams open");
        *failures.lock().unwrap()[0].lock().unwrap() = Some("stream build failed: gone".into());
        assert_eq!(
            router.stopped_mic(),
            Some(StoppedDevice {
                name: "in:test".into(),
                reason: "stream build failed: gone".into(),
            })
        );
        assert_eq!(router.stopped_output(), None);
    }

    #[test]
    fn an_idle_stopped_bus_and_lane_are_opened_afresh_by_the_next_call() {
        // A device that came back after its stream gave up must not stay
        // dead for every later call just because the router kept the slot.
        let (mut router, opened, failures) = order_router(false);
        let mic = MicId::new("in:test");
        let out = OutputId::new("out:test");
        let (_audio, tx, mix_id) = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("bus opens");
        router
            .bind_mic(
                &mic,
                (tx, throwaway_waker(), Arc::default()),
                StreamConfig::default(),
            )
            .expect("mic opens");
        for cell in failures.lock().unwrap().iter() {
            *cell.lock().unwrap() = Some("stream build failed: gone".into());
        }
        // Hang up: the call leaves the bus and unbinds the mic.
        router.unbind_mic(&mic);
        router.remove_from_bus(&out, mix_id);

        let (_audio, tx, _) = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("bus reopens");
        router
            .bind_mic(
                &mic,
                (tx, throwaway_waker(), Arc::default()),
                StreamConfig::default(),
            )
            .expect("mic reopens");
        assert_eq!(
            *opened.lock().unwrap(),
            vec!["output", "input", "output", "input"]
        );
        assert_eq!(router.stopped_output(), None);
        assert_eq!(router.stopped_mic(), None);
    }

    #[test]
    fn a_stopped_bus_still_carrying_a_call_is_left_in_place() {
        // Reopening under a live call would drop its mixer lane; the call
        // keeps its (reported) failure instead.
        let (mut router, opened, failures) = order_router(false);
        let out = OutputId::new("out:test");
        let _first = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("bus opens");
        *failures.lock().unwrap()[0].lock().unwrap() = Some("stream build failed: gone".into());
        let _second = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("second call joins");
        assert_eq!(*opened.lock().unwrap(), vec!["output"]);
        assert_eq!(router.bus_call_count(&out), 2);
    }

    // ---- Speaker monitor ----------------------------------------------------

    /// Two outputs (`out:test`, the main one, and `out:mon`, the monitor),
    /// with every opened source kept per device so a test can pull either,
    /// and a failure cell per device so a test can stop one.
    #[derive(Clone, Default)]
    struct MonBackend {
        sources: Arc<Mutex<HashMap<String, Box<dyn OutputSource>>>>,
        failures: Arc<Mutex<HashMap<String, FailureCell>>>,
        opened: Arc<Mutex<Vec<String>>>,
    }

    impl MonBackend {
        fn pull(&self, device: &str, n: usize) -> Vec<f32> {
            let mut out = vec![0.0_f32; n];
            if let Some(src) = self.sources.lock().unwrap().get_mut(device) {
                src.read(&mut out);
            }
            out
        }
        fn fail(&self, device: &str, why: &str) {
            *self.failures.lock().unwrap()[device].lock().unwrap() = Some(why.into());
        }
        fn opened(&self) -> Vec<String> {
            self.opened.lock().unwrap().clone()
        }
    }

    impl crate::AudioBackend for MonBackend {
        fn devices(&self) -> Result<Vec<crate::DeviceInfo>, AudioError> {
            let dev = |dir, tag: &str| crate::DeviceInfo {
                id: crate::DeviceId::new(tag.to_string()),
                name: tag.to_string(),
                direction: dir,
                channels: 1,
                native_sample_rates: vec![8_000],
            };
            Ok(vec![
                dev(Direction::Input, "in:test"),
                dev(Direction::Output, "out:test"),
                dev(Direction::Output, "out:mon"),
            ])
        }
        fn default_input(&self) -> Option<crate::DeviceInfo> {
            None
        }
        fn default_output(&self) -> Option<crate::DeviceInfo> {
            None
        }
        fn open_input(
            &self,
            _d: &crate::DeviceInfo,
            _c: StreamConfig,
            _sink: Box<dyn InputSink>,
            _overruns: Arc<AtomicU64>,
        ) -> Result<Box<dyn StreamHandle>, AudioError> {
            Ok(Box::new(FlagHandle {
                failure: FailureCell::default(),
            }))
        }
        fn open_output(
            &self,
            d: &crate::DeviceInfo,
            _c: StreamConfig,
            s: Box<dyn OutputSource>,
        ) -> Result<Box<dyn StreamHandle>, AudioError> {
            let id = d.id.as_str().to_string();
            self.opened.lock().unwrap().push(id.clone());
            self.sources.lock().unwrap().insert(id.clone(), s);
            let failure = FailureCell::default();
            self.failures
                .lock()
                .unwrap()
                .insert(id, Arc::clone(&failure));
            Ok(Box::new(FlagHandle { failure }))
        }
    }

    fn mon_router() -> (AudioRouter, MonBackend) {
        let backend = MonBackend::default();
        (AudioRouter::new(Box::new(backend.clone())), backend)
    }

    /// 20 ms of audio with no zero sample, so silence in the monitor's
    /// output can only be its own.
    fn nonzero_frame(k: usize) -> Vec<i16> {
        #[allow(clippy::cast_possible_truncation, clippy::cast_possible_wrap)]
        (0..160)
            .map(|i| 1_000 + ((k * 160 + i) * 37 % 4_000) as i16)
            .collect()
    }

    #[test]
    fn monitor_gets_exactly_the_bus_samples() {
        let (mut router, backend) = mon_router();
        router.set_monitor(Some("out:mon")).opened.unwrap();
        router.set_monitor_gain(0.5);
        let (record_tap, record) = astar_record::tap::tap_channel(1_024);
        router.set_heard_tap(HeardConsumer::Record, Some(record_tap));
        let (call, _, _) = router
            .open_monitor_call(&OutputId::new("out:test"), StreamConfig::default())
            .expect("bus opens");
        assert_eq!(router.monitor_state(), MonitorState::Playing);
        let mut played = Vec::new();
        for k in 0..200 {
            call.rx_frames
                .send(RxFrame::from(nonzero_frame(k)))
                .unwrap();
            backend.pull("out:test", 160);
            played.extend(backend.pull("out:mon", 160));
        }
        let fed: Vec<f32> = drain(&record)
            .into_iter()
            .flat_map(|c| c.samples)
            .map(|s| f32::from(s) / 32_767.0)
            .collect();
        // Silence is only ever the ring starting up or running dry; every
        // sample the bus fed the device is non-zero.
        let heard: Vec<f32> = played.into_iter().filter(|&s| s != 0.0).collect();
        assert!(
            heard.len() > 100 * 160,
            "the monitor played {} samples",
            heard.len()
        );
        for (i, (m, f)) in heard.iter().zip(&fed).enumerate() {
            assert!(
                (m - f * 0.5).abs() <= 1.0 / 32_767.0,
                "sample {i}: monitor {m}, bus {f} x 0.5"
            );
        }
    }

    #[test]
    fn monitor_failure_leaves_main_output_untouched() {
        let run = |with_monitor: bool| {
            let (mut router, backend) = mon_router();
            if with_monitor {
                router.set_monitor(Some("out:mon")).opened.unwrap();
            }
            let (call, _, _) = router
                .open_monitor_call(&OutputId::new("out:test"), StreamConfig::default())
                .expect("bus opens");
            if with_monitor {
                backend.fail("out:mon", "device unplugged");
            }
            let mut main = Vec::new();
            for k in 0..50 {
                call.rx_frames
                    .send(RxFrame::from(nonzero_frame(k)))
                    .unwrap();
                main.extend(backend.pull("out:test", 160));
            }
            (main, router.monitor_state(), router.output_count())
        };
        let (plain, plain_state, _) = run(false);
        let (monitored, state, outputs) = run(true);
        assert_eq!(plain_state, MonitorState::Off);
        assert_eq!(monitored, plain, "the main output is unchanged");
        assert_eq!(state, MonitorState::Unavailable("device unplugged".into()));
        assert_eq!(outputs, 1, "the main bus is still open");
    }

    #[test]
    fn monitor_on_same_device_as_output_is_refused() {
        // Chosen while the bus is open.
        let (mut router, backend) = mon_router();
        let _call = router
            .open_monitor_call(&OutputId::new("out:test"), StreamConfig::default())
            .expect("bus opens");
        router.set_monitor(Some("out:test")).opened.unwrap();
        assert_eq!(
            router.monitor_state(),
            MonitorState::Unavailable("same device as the output".into())
        );
        assert_eq!(backend.opened(), ["out:test"], "nothing opened twice");

        // Chosen before the bus opens.
        let (mut router, backend) = mon_router();
        router.set_monitor(Some("out:test")).opened.unwrap();
        let _call = router
            .open_monitor_call(&OutputId::new("out:test"), StreamConfig::default())
            .expect("bus opens");
        assert_eq!(
            router.monitor_state(),
            MonitorState::Unavailable("same device as the output".into())
        );
        assert_eq!(backend.opened(), ["out:test"], "nothing opened twice");
    }

    #[test]
    fn the_monitor_opens_with_the_first_bus_and_closes_with_the_last() {
        let (mut router, backend) = mon_router();
        router.set_monitor(Some("out:mon")).opened.unwrap();
        assert_eq!(
            router.monitor_state(),
            MonitorState::Off,
            "no bus, no stream"
        );
        assert_eq!(backend.opened(), Vec::<String>::new());
        let out = OutputId::new("out:test");
        let (_call, _, mix_id) = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("bus opens");
        assert_eq!(backend.opened(), ["out:test", "out:mon"]);
        assert_eq!(router.monitor_state(), MonitorState::Playing);

        router.remove_from_bus(&out, mix_id);
        let closed = router.close_output(&out).expect("the bus closes");
        // One handle carries both streams; its failure is the bus's.
        backend.fail("out:mon", "monitor gone");
        assert_eq!(closed.failure(), None);
        backend.fail("out:test", "bus gone");
        assert_eq!(closed.failure(), Some("bus gone".into()));
        drop(closed);
        assert_eq!(
            router.monitor_state(),
            MonitorState::Off,
            "closed with the last bus"
        );
        assert!(
            router.heard_taps[HeardConsumer::Monitor.index()].is_none(),
            "and its tap is gone"
        );

        // The next call opens it again.
        let _again = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("bus reopens");
        assert_eq!(
            backend.opened(),
            ["out:test", "out:mon", "out:test", "out:mon"]
        );
        assert_eq!(router.monitor_state(), MonitorState::Playing);

        // And turning it off closes it at once.
        let change = router.set_monitor(None);
        change.opened.unwrap();
        assert!(change.closed.is_some(), "the closed stream is handed back");
        assert_eq!(router.monitor_state(), MonitorState::Off);
        assert!(router.heard_taps[HeardConsumer::Monitor.index()].is_none());
    }

    #[test]
    fn choosing_the_monitor_mid_call_opens_it_now() {
        let (mut router, backend) = mon_router();
        let _call = router
            .open_monitor_call(&OutputId::new("out:test"), StreamConfig::default())
            .expect("bus opens");
        router.set_monitor(Some("out:mon")).opened.unwrap();
        assert_eq!(backend.opened(), ["out:test", "out:mon"]);
        assert_eq!(router.monitor_state(), MonitorState::Playing);
    }

    #[test]
    fn a_monitor_device_that_does_not_exist_is_unavailable() {
        let (mut router, _backend) = mon_router();
        let _call = router
            .open_monitor_call(&OutputId::new("out:test"), StreamConfig::default())
            .expect("bus opens");
        assert!(router.set_monitor(Some("out:gone")).opened.is_err());
        assert!(matches!(
            router.monitor_state(),
            MonitorState::Unavailable(_)
        ));
    }

    #[test]
    fn monitor_gain_clamps() {
        let (router, _backend) = mon_router();
        assert!(
            (router.monitor_gain() - 1.0).abs() < f32::EPSILON,
            "unity by default"
        );
        router.set_monitor_gain(9.0);
        assert!((router.monitor_gain() - 4.0).abs() < f32::EPSILON);
        router.set_monitor_gain(-1.0);
        assert!(router.monitor_gain().abs() < f32::EPSILON);
        router.set_monitor_gain(f32::NAN);
        assert!(
            router.monitor_gain().abs() < f32::EPSILON,
            "NaN reads as silent"
        );
        assert!(!router.monitor_muted());
        router.set_monitor_muted(true);
        assert!(router.monitor_muted());
    }

    #[test]
    fn a_bus_opening_on_the_monitors_device_closes_the_monitor() {
        let (mut router, backend) = mon_router();
        router.set_monitor(Some("out:mon")).opened.unwrap();
        let _first = router
            .open_monitor_call(&OutputId::new("out:test"), StreamConfig::default())
            .expect("bus opens");
        assert_eq!(router.monitor_state(), MonitorState::Playing);
        let _second = router
            .open_monitor_call(&OutputId::new("out:mon"), StreamConfig::default())
            .expect("a bus opens on the monitor's device");
        assert_eq!(
            router.monitor_state(),
            MonitorState::Unavailable(MONITOR_SAME_DEVICE.into())
        );
        assert!(router.heard_taps[HeardConsumer::Monitor.index()].is_none());
        assert_eq!(backend.opened(), ["out:test", "out:mon", "out:mon"]);
    }

    #[test]
    fn a_failed_monitor_loses_its_tap_once_noticed() {
        let out = OutputId::new("out:test");
        let monitor_slot_set = |router: &AudioRouter| {
            router.outputs[&out].heard[HeardConsumer::Monitor.index()].is_set()
        };

        // Noticed by `monitor_state`.
        let (mut router, backend) = mon_router();
        router.set_monitor(Some("out:mon")).opened.unwrap();
        let _call = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("bus opens");
        assert!(monitor_slot_set(&router));
        backend.fail("out:mon", "device unplugged");
        assert_eq!(
            router.monitor_state(),
            MonitorState::Unavailable("device unplugged".into())
        );
        assert!(!monitor_slot_set(&router), "the bus's slot is cleared");

        // Noticed by the next bus open, which also keeps it from new buses.
        let (mut router, backend) = mon_router();
        router.set_monitor(Some("out:mon")).opened.unwrap();
        let _first = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("bus opens");
        backend.fail("out:mon", "device unplugged");
        let _second = router
            .open_monitor_call(&out, StreamConfig::default())
            .expect("a second call joins the bus");
        assert!(!monitor_slot_set(&router), "the bus's slot is cleared");
        assert!(router.heard_taps[HeardConsumer::Monitor.index()].is_none());
        assert_eq!(
            router.monitor_state(),
            MonitorState::Unavailable("device unplugged".into()),
            "the reason is kept"
        );
    }
}
