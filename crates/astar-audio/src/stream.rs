// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Stream traits and cpal-backed implementation.
//!
//! # Threading model
//!
//! cpal's `Stream` is `!Send` on several host backends (notably `CoreAudio`
//! pre-0.16 and ALSA in some configurations). To still expose a `Send`
//! [`StreamHandle`] — which the public [`AudioBackend`](crate::AudioBackend)
//! API requires so consumers can stash handles in `Arc<Mutex<...>>` —
//! we own the cpal stream on a dedicated thread and communicate via
//! [`std::sync::mpsc`] channels. The thread parks on the channel; on each
//! control message (`Pause`, `Resume`, `Stop`) it pokes the cpal stream
//! and either continues waiting or exits.
//!
//! The audio callback itself still runs on cpal's audio thread — the data
//! callback never touches the channel. The error callback does, once, when
//! the device changes rate or format under the stream or goes away: the
//! worker then rebuilds the stream on the device's new format over the same
//! sink or source, so the call it feeds survives (see `StreamFactory`).
// Without `device-audio` only the traits and the backend-neutral helpers
// stay; the cpal plumbing they serve (control channel, timeouts, the
// callback bodies) compiles but has no caller.
#![cfg_attr(not(feature = "device-audio"), allow(dead_code, unused_imports))]
// Audio code does lots of intentional numeric casts (sample format
// conversion, frame-count math). These are sound for the value ranges
// involved and the alternatives (try_from + panic / log) are noisier than
// they're worth on the hot path.
#![allow(
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    clippy::cast_precision_loss,
    clippy::cast_lossless,
    clippy::cast_possible_wrap,
    clippy::too_many_lines,
    clippy::similar_names,
    clippy::float_cmp
)]

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
#[cfg(feature = "device-audio")]
use std::sync::mpsc::channel;
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender};
use std::thread::JoinHandle;
use std::time::Duration;

#[cfg(feature = "device-audio")]
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
#[cfg(feature = "device-audio")]
use cpal::{BufferSize, SampleFormat, StreamConfig as CpalConfig};

use crate::device::DeviceInfo;
#[cfg(feature = "device-audio")]
use crate::device::{DeviceId, Direction};
use crate::error::AudioError;
use crate::meter::peak;
use crate::resample::AntiAliasResampler;

/// Stream configuration the caller asks for. The backend negotiates
/// against device capabilities and resamples if needed.
#[derive(Debug, Clone, Copy)]
pub struct StreamConfig {
    /// Target sample rate at the trait boundary (e.g. 8000 for IAX2 voice).
    pub sample_rate: u32,
    /// Channel count at the trait boundary. Typically 1 for voice.
    pub channels: u16,
    /// Requested buffer size in milliseconds. The backend uses this as a
    /// hint when configuring cpal; the actual buffer size may differ.
    pub buffer_ms: u32,
}

impl Default for StreamConfig {
    fn default() -> Self {
        Self {
            sample_rate: 8_000,
            channels: 1,
            buffer_ms: 20,
        }
    }
}

/// Sink that the input callback drains samples *into*.
///
/// Called from cpal's audio thread; implementations must not block.
pub trait InputSink: Send {
    /// Receive a slice of samples already converted to the requested
    /// [`StreamConfig::sample_rate`] / channel count. `meter` is the peak
    /// amplitude over the original device-rate callback buffer, in
    /// `0.0..=1.0`.
    fn write(&mut self, samples: &[f32], meter: f32);

    /// Optional DSP at the DEVICE's rate, run after the mono downmix and
    /// **before** the anti-alias resampler
    /// (`docs/design/noise-suppression.md`).
    ///
    /// This is the only place in the capture path that sees full-band
    /// audio: `open_input` opens cpal at the device's native rate — 48 kHz
    /// on essentially every Mac and USB radio interface — and decimates to
    /// the 8 or 16 kHz pipeline rate inside the callback. Anything that
    /// needs the full band, or that is trained on one specific rate, has to
    /// run here or not at all. Cleaning broadband noise before decimation
    /// is also the right order on its own merits.
    ///
    /// `samples` is mono at `device_rate` and may be replaced wholesale:
    /// the hook is **not** length-preserving, because a stage with a fixed
    /// frame size holds a remainder between callbacks.
    ///
    /// Called from cpal's audio thread, on the same thread as
    /// [`InputSink::write`], so `&mut self` needs no extra synchronisation.
    /// Implementations must not block or allocate.
    ///
    /// The default body does nothing, which is what keeps every existing
    /// `InputSink` — including the test doubles across `astar-iax`,
    /// `astar-station` and `astar-inspect` — compiling untouched.
    fn device_rate_stage(&mut self, _samples: &mut Vec<f32>, _device_rate: u32) {}
}

/// Source the output callback pulls samples *from*.
///
/// Called from cpal's audio thread; implementations must not block.
pub trait OutputSource: Send {
    /// Fill `out` with up to `out.len()` samples at the requested
    /// [`StreamConfig::sample_rate`] / channel count. Returns the number
    /// of samples actually written; the caller zero-fills the trailing
    /// slots so partial fills are safe.
    fn read(&mut self, out: &mut [f32]) -> usize;

    /// The device played `samples` mono samples of silence at `rate`, because
    /// [`Self::read`] had nothing left. `rate` is the rate of whoever padded,
    /// which on a resampled device is the device's own.
    ///
    /// Together with the samples `read` returned, that is all the device
    /// played. The rest of a request `read` could not fill was not played: a
    /// caller may ask for more than it needs. So a source that follows the
    /// sound in real time, as the spectrum of
    /// [`OutputBus`](crate::router::OutputBus) does, counts its silence here.
    ///
    /// `samples` is at most one callback's worth: a source may do work for
    /// every one of them before it returns, as `OutputBus` does, which turns
    /// them into FFTs while it holds the spectrum's lock.
    ///
    /// Whoever pads after a short read calls it, and a source that wraps
    /// another must forward it. Called on the same thread as `read`;
    /// implementations must not block or allocate. The default does nothing.
    fn played_silence(&mut self, _samples: usize, _rate: u32) {}

    /// Called once per cpal callback after rendering, with the post-mix
    /// peak amplitude in `0.0..=1.0`. Default impl discards.
    fn meter(&mut self, _level: f32) {}
}

/// Opaque handle to a running stream. Drop to stop; or call `stop()` /
/// `pause()` / `resume()` explicitly.
pub trait StreamHandle: Send {
    /// Stop the stream and join its worker thread. Consumes the handle.
    fn stop(self: Box<Self>);
    /// Pause sample delivery (cpal `pause()`).
    fn pause(&self) -> Result<(), AudioError>;
    /// Resume sample delivery (cpal `play()`).
    fn resume(&self) -> Result<(), AudioError>;

    /// Why the stream stopped for good, or `None` while it is healthy.
    ///
    /// A stream whose device changes rate or format under it (a Bluetooth
    /// headset switching to hands-free) or goes away is rebuilt on the
    /// device's new format; this is set only once every rebuild has failed,
    /// so a caller can say the speaker or mic stopped instead of carrying on
    /// silently. Defaults to `None`, which keeps the test doubles across the
    /// workspace compiling untouched.
    fn failure(&self) -> Option<String> {
        None
    }
}

/// Control message sent from the public `StreamHandle` methods to the
/// stream-owning thread.
enum Ctl {
    Pause,
    Resume,
    Stop,
}

/// Reply channel: the stream thread sends back the outcome of a control op.
type CtlReply = Sender<Result<(), AudioError>>;

/// How long to wait for the stream thread to answer a control message
/// (iax-8d21). Pausing or resuming a HEALTHY `CoreAudio` stream is
/// sub-millisecond; this bound exists only for the case where the device has
/// been physically removed and the call never returns at all.
const CTL_REPLY_TIMEOUT: Duration = Duration::from_secs(1);

/// How long to wait for the stream thread to finish shutting down — pausing
/// the stream and then dropping it, both `CoreAudio` calls that can wedge on
/// a removed device (iax-8d21).
///
/// Kept to one second deliberately: a station tears down an input AND an
/// output stream, each of which can burn both this and `CTL_REPLY_TIMEOUT`,
/// so the worst-case Quit with a wedged device is ~4s. A healthy stop is
/// sub-millisecond, so this is still three orders of magnitude of headroom.
const SHUTDOWN_TIMEOUT: Duration = Duration::from_secs(1);

/// How long to wait for a newly-spawned stream thread to report whether it
/// opened the device (iax-8d21). Generous, because a first open of a real
/// device takes a noticeable fraction of a second; bounded, because a device
/// that vanished mid-open never answers at all — and this wait runs on the
/// CALLER's thread, which for astar is the dial.
const BUILD_TIMEOUT: Duration = Duration::from_secs(5);

/// Wait for a control reply, bounded by `timeout`.
///
/// A free function so the policy is unit-testable without a sound card: the
/// wedged-device case is precisely the one no test can provoke through cpal.
fn await_reply(rx: &Receiver<Result<(), AudioError>>, timeout: Duration) -> Result<(), AudioError> {
    match rx.recv_timeout(timeout) {
        Ok(res) => res,
        Err(RecvTimeoutError::Timeout) => Err(AudioError::StreamControl(
            "audio device did not respond (disabled) — it was most likely unplugged".into(),
        )),
        Err(RecvTimeoutError::Disconnected) => {
            Err(AudioError::StreamControl("reply channel closed".into()))
        }
    }
}

/// Join `handle`, but only once the thread signals it has finished, and only
/// if it does so within `timeout`. Returns `true` when it was joined.
///
/// On timeout the handle is DROPPED WITHOUT JOINING: the thread is detached
/// and left wherever `CoreAudio` stranded it, leaking that thread and its
/// `cpal::Stream`.
///
/// The leak is the deliberate trade (iax-8d21). The thread is blocked inside
/// the OS on a device that no longer exists — nothing this process does frees
/// it sooner, and joining it is exactly what froze the application, including
/// its Quit path, since `Station`'s `Drop` chain runs through here. A leaked
/// thread on a hot-unplugged device is recoverable; an app that cannot be
/// quit is not. In practice the stranded call returns by itself once the OS
/// finishes tearing the device down, and the thread then exits on its own.
fn join_before(handle: JoinHandle<()>, done: &Receiver<()>, timeout: Duration) -> bool {
    if done.recv_timeout(timeout).is_ok() {
        // Signalled: this join is guaranteed not to block.
        let _ = handle.join();
        return true;
    }
    tracing::error!(
        "audio stream thread did not shut down within {timeout:?} — detaching it. The device was \
         most likely unplugged while in use; this leaks one thread and its cpal stream rather \
         than hanging the caller (iax-8d21)."
    );
    drop(handle);
    false
}

#[cfg(feature = "device-audio")]
/// Concrete `StreamHandle` over a dedicated stream-owning thread.
struct CpalStreamHandle {
    tx: Sender<WorkerMsg>,
    join: Option<JoinHandle<()>>,
    /// Signalled by the stream thread once it has paused AND dropped the
    /// `cpal::Stream` — i.e. once joining it cannot block.
    done: Receiver<()>,
    /// Set by the worker when its stream stopped and every rebuild failed.
    failure: Arc<std::sync::Mutex<Option<String>>>,
}

#[cfg(feature = "device-audio")]
impl CpalStreamHandle {
    fn send(&self, ctl: Ctl) -> Result<(), AudioError> {
        let (reply_tx, reply_rx) = channel::<Result<(), AudioError>>();
        self.tx
            .send(WorkerMsg::Ctl(ctl, reply_tx))
            .map_err(|_| AudioError::StreamControl("stream thread gone".into()))?;
        await_reply(&reply_rx, CTL_REPLY_TIMEOUT)
    }

    /// Ask the thread to stop and wait for it, bounded. Shared by `stop()`
    /// and `Drop` so both behave identically when the device is wedged.
    fn shutdown(&mut self) {
        let _ = self.send(Ctl::Stop);
        if let Some(j) = self.join.take() {
            join_before(j, &self.done, SHUTDOWN_TIMEOUT);
        }
    }
}

#[cfg(feature = "device-audio")]
impl StreamHandle for CpalStreamHandle {
    fn stop(mut self: Box<Self>) {
        self.shutdown();
    }

    fn pause(&self) -> Result<(), AudioError> {
        self.send(Ctl::Pause)
    }

    fn resume(&self) -> Result<(), AudioError> {
        self.send(Ctl::Resume)
    }

    fn failure(&self) -> Option<String> {
        self.failure.lock().ok().and_then(|f| f.clone())
    }
}

#[cfg(feature = "device-audio")]
impl Drop for CpalStreamHandle {
    fn drop(&mut self) {
        // A handle dropped without `stop` still has to tell the thread to
        // shut down, or the cpal Stream leaks — bounded exactly as `stop` is,
        // since this Drop runs on `Station`'s teardown path and an unbounded
        // wait here is an application that cannot be quit.
        self.shutdown();
    }
}

/// Top-level audio backend trait.
///
/// Implementations are object-safe: callers can hold `Box<dyn AudioBackend>`
/// (e.g. to inject a mock during tests).
pub trait AudioBackend: Send + Sync {
    /// Enumerate all input and output devices on the host.
    fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError>;

    /// Default input device, if the host reports one.
    fn default_input(&self) -> Option<DeviceInfo>;

    /// Default output device, if the host reports one.
    fn default_output(&self) -> Option<DeviceInfo>;

    /// The rate a capture stream on `device` would open at, WITHOUT opening
    /// one — `None` when it cannot be determined.
    ///
    /// `device` is a name substring as the rest of the API takes it, or
    /// `None` for the system default. This exists so a UI can say which
    /// noise-reduction chain will run before anything is capturing, which is
    /// when someone configures it; see `DenoiseStatus::predicted`.
    ///
    /// It costs a host construction and one enumeration — measured at about
    /// 1.4 ms for the default device and 0.9 ms for a named one on an
    /// M-series Mac. That is far too much to pay per snapshot poll (~20 Hz
    /// would be ~2.8% of a core to redraw a caption), so callers must cache
    /// it and refresh only when the selected device changes.
    ///
    /// Defaults to `None`, which keeps every existing backend — the null
    /// backend and the test doubles across astar-iax, astar-station and
    /// astar-inspect — compiling untouched, and reads as "unknown" rather
    /// than as a wrong answer.
    fn input_capture_rate(&self, _device: Option<&str>) -> Option<u32> {
        None
    }

    /// Open an input (capture) stream on `device` with `config`, piping
    /// samples into `sink`. The returned handle keeps the stream alive
    /// until dropped or `stop()`d.
    ///
    /// `overruns` is a shared cumulative counter the capture thread bumps each
    /// time it detects a dropped input buffer (a hole in the captured PCM — the
    /// lead suspect for choppy TX, iax-5530/iax-9e55). A plain `u64` health
    /// counter, credential-free; surfaced in the snapshot as `tx_capture_overruns`.
    fn open_input(
        &self,
        device: &DeviceInfo,
        config: StreamConfig,
        sink: Box<dyn InputSink>,
        overruns: Arc<AtomicU64>,
    ) -> Result<Box<dyn StreamHandle>, AudioError>;

    /// Open an output (playback) stream on `device` with `config`,
    /// pulling samples from `source`.
    fn open_output(
        &self,
        device: &DeviceInfo,
        config: StreamConfig,
        source: Box<dyn OutputSource>,
    ) -> Result<Box<dyn StreamHandle>, AudioError>;
}

#[cfg(feature = "device-audio")]
/// cpal-backed implementation of [`AudioBackend`].
///
/// Constructed with [`CpalBackend::new`]; uses cpal's default host.
pub struct CpalBackend {
    host: cpal::Host,
}

#[cfg(feature = "device-audio")]
impl CpalBackend {
    /// Build a backend using cpal's default host (`CoreAudio` on macOS,
    /// WASAPI on Windows, ALSA/`PipeWire` on Linux).
    #[must_use]
    pub fn new() -> Self {
        Self {
            host: cpal::default_host(),
        }
    }

    fn enumerate(&self) -> Result<Vec<DeviceInfo>, AudioError> {
        let mut out = Vec::new();

        // Inputs.
        let inputs = self
            .host
            .input_devices()
            .map_err(|e| AudioError::Enumeration(e.to_string()))?;
        for dev in inputs {
            let name = device_name(&dev);
            let (channels, rates) = match dev.default_input_config() {
                Ok(cfg) => (cfg.channels(), vec![cfg.sample_rate()]),
                Err(_) => (1, Vec::new()),
            };
            out.push(DeviceInfo {
                id: DeviceId::new(format!("in:{name}")),
                name,
                direction: Direction::Input,
                channels,
                native_sample_rates: rates,
            });
        }

        // Outputs.
        let outputs = self
            .host
            .output_devices()
            .map_err(|e| AudioError::Enumeration(e.to_string()))?;
        for dev in outputs {
            let name = device_name(&dev);
            let (channels, rates) = match dev.default_output_config() {
                Ok(cfg) => (cfg.channels(), vec![cfg.sample_rate()]),
                Err(_) => (2, Vec::new()),
            };
            out.push(DeviceInfo {
                id: DeviceId::new(format!("out:{name}")),
                name,
                direction: Direction::Output,
                channels,
                native_sample_rates: rates,
            });
        }

        Ok(out)
    }

    /// Locate a cpal device by `DeviceId` (the "in:<name>" / "out:<name>"
    /// strings produced by `enumerate`).
    fn find_device(&self, id: &DeviceId) -> Result<(cpal::Device, bool), AudioError> {
        let s = id.as_str();
        let (is_input, name) = if let Some(rest) = s.strip_prefix("in:") {
            (true, rest.to_string())
        } else if let Some(rest) = s.strip_prefix("out:") {
            (false, rest.to_string())
        } else {
            return Err(AudioError::DeviceNotFound(s.to_string()));
        };

        let iter: Box<dyn Iterator<Item = cpal::Device>> = if is_input {
            Box::new(
                self.host
                    .input_devices()
                    .map_err(|e| AudioError::Enumeration(e.to_string()))?,
            )
        } else {
            Box::new(
                self.host
                    .output_devices()
                    .map_err(|e| AudioError::Enumeration(e.to_string()))?,
            )
        };
        for dev in iter {
            if device_name(&dev) == name {
                return Ok((dev, is_input));
            }
        }
        Err(AudioError::DeviceNotFound(name))
    }
}

/// The capture rate to ask a device for when it offers a choice
/// (`docs/design/noise-suppression.md`).
///
/// 48 kHz is what any 48 kHz-trained device-rate stage requires — RNNoise's
/// 480-sample frame *is* 10 ms only at this rate, its band table is in Hz
/// and its pitch periods are in samples, so it is not resamplable. It is
/// also the better decimation on its own: 48 → 8 kHz is a clean 6:1 where
/// 44.1 → 8 kHz is 5.5125:1.
pub const PREFERRED_CAPTURE_RATE: u32 = 48_000;

/// Pick the capture rate: `want` if any advertised range covers it, else
/// `fallback` (the device's own default).
///
/// `ranges` is `(min, max)` per advertised format, already narrowed to those
/// matching the default config's channel count and sample format — asking
/// for 48 kHz is not worth silently changing either of those, because the
/// callback's downmix and its `SampleFormat` match arm are built from them.
///
/// A device that cannot offer 48 kHz is not an error. It keeps its default
/// rate and the 48 kHz-only stage declines to run; see
/// [`CaptureCapability`].
#[must_use]
pub fn choose_capture_rate(ranges: &[(u32, u32)], want: u32, fallback: u32) -> u32 {
    if ranges.iter().any(|&(lo, hi)| (lo..=hi).contains(&want)) {
        want
    } else {
        fallback
    }
}

/// What the capture path can offer a device-rate DSP stage, as opened.
///
/// Read-only, and reported rather than inferred: without it the 48 kHz
/// guard is invisible, and a mic that sounds different from everyone
/// else's is indistinguishable from a bug.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CaptureCapability {
    /// The rate the stream was actually opened at.
    pub device_rate: u32,
    /// Whether that rate can drive a 48 kHz-only stage.
    pub full_band: bool,
}

impl CaptureCapability {
    /// Classify an opened stream's rate.
    #[must_use]
    pub fn at(device_rate: u32) -> Self {
        Self {
            device_rate,
            full_band: device_rate == PREFERRED_CAPTURE_RATE,
        }
    }
}

#[cfg(feature = "device-audio")]
/// A device's human-readable name, or a placeholder when the host won't say.
///
/// cpal 0.18 dropped `Device::name()` for `description()`, which returns a
/// whole `DeviceDescription` — manufacturer, driver, bus type, direction.
/// astar identifies devices by name, because that is what the app persists
/// in its `audio.input` / `audio.output` defaults, so the name is still all
/// this wants; the rest of the description is there to be used the day the
/// device list wants to show more than a string.
///
/// The `<unknown>` fallback matches what `enumerate` records for a device
/// whose description fails, which is what makes `find_device` able to find
/// one again. The old code compared against `""` there and so could never
/// match a device it had itself listed as `<unknown>`.
fn device_name(dev: &cpal::Device) -> String {
    dev.description()
        .map_or_else(|_| "<unknown>".to_string(), |d| d.name().to_string())
}

#[cfg(feature = "device-audio")]
impl Default for CpalBackend {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(feature = "device-audio")]
impl AudioBackend for CpalBackend {
    fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError> {
        self.enumerate()
    }

    fn input_capture_rate(&self, device: Option<&str>) -> Option<u32> {
        // Same selection the capture path makes, so the prediction cannot
        // disagree with what `open_input` will actually do: match the
        // requested name (case-insensitively, as `find_device` does), keep
        // the default config's channel count and sample format, and prefer
        // 48 kHz among the ranges that survive.
        let dev = match device {
            Some(q) => {
                let want = q.to_lowercase();
                self.host
                    .input_devices()
                    .ok()?
                    .find(|d| device_name(d).to_lowercase().contains(&want))?
            }
            None => self.host.default_input_device()?,
        };
        let supported = dev.default_input_config().ok()?;
        let ranges: Vec<(u32, u32)> = dev
            .supported_input_configs()
            .map(|it| {
                it.filter(|r| {
                    r.channels() == supported.channels()
                        && r.sample_format() == supported.sample_format()
                })
                .map(|r| (r.min_sample_rate(), r.max_sample_rate()))
                .collect()
            })
            .unwrap_or_default();
        Some(choose_capture_rate(
            &ranges,
            PREFERRED_CAPTURE_RATE,
            supported.sample_rate(),
        ))
    }

    fn default_input(&self) -> Option<DeviceInfo> {
        let dev = self.host.default_input_device()?;
        let name = device_name(&dev);
        let cfg = dev.default_input_config().ok();
        Some(DeviceInfo {
            id: DeviceId::new(format!("in:{name}")),
            name,
            direction: Direction::Input,
            channels: cfg
                .as_ref()
                .map_or(1, cpal::SupportedStreamConfig::channels),
            native_sample_rates: cfg.map(|c| vec![c.sample_rate()]).unwrap_or_default(),
        })
    }

    fn default_output(&self) -> Option<DeviceInfo> {
        let dev = self.host.default_output_device()?;
        let name = device_name(&dev);
        let cfg = dev.default_output_config().ok();
        Some(DeviceInfo {
            id: DeviceId::new(format!("out:{name}")),
            name,
            direction: Direction::Output,
            channels: cfg
                .as_ref()
                .map_or(2, cpal::SupportedStreamConfig::channels),
            native_sample_rates: cfg.map(|c| vec![c.sample_rate()]).unwrap_or_default(),
        })
    }

    fn open_input(
        &self,
        device: &DeviceInfo,
        config: StreamConfig,
        sink: Box<dyn InputSink>,
        overruns: Arc<AtomicU64>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        let (dev, is_input) = self.find_device(&device.id)?;
        if !is_input {
            return Err(AudioError::DeviceNotFound(format!(
                "{} is not an input device",
                device.name
            )));
        }

        let factory = InputFactory {
            dev,
            name: device.name.clone(),
            target_rate: config.sample_rate,
            target_channels: config.channels,
            sink: Arc::new(std::sync::Mutex::new(sink)),
            overruns,
        };
        spawn_worker(factory, "input", RetryPolicy::DEFAULT)
    }

    fn open_output(
        &self,
        device: &DeviceInfo,
        config: StreamConfig,
        source: Box<dyn OutputSource>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        let (dev, is_input) = self.find_device(&device.id)?;
        if is_input {
            return Err(AudioError::DeviceNotFound(format!(
                "{} is not an output device",
                device.name
            )));
        }
        let factory = OutputFactory {
            dev,
            target_rate: config.sample_rate,
            target_channels: config.channels,
            source: Arc::new(std::sync::Mutex::new(source)),
        };
        spawn_worker(factory, "output", RetryPolicy::DEFAULT)
    }
}

#[cfg(feature = "device-audio")]
/// Messages a stream worker thread receives: control from its handle, and
/// device-loss reports from the error callback of the stream it is running.
enum WorkerMsg {
    /// A control op from [`CpalStreamHandle`], answered on the reply channel.
    Ctl(Ctl, CtlReply),
    /// The stream built as `generation` reported that its device changed
    /// rate or format, or went away. Reports from a stream the worker has
    /// already replaced carry an older generation and are ignored.
    DeviceLost { generation: u64, reason: String },
}

#[cfg(feature = "device-audio")]
/// Whether a cpal stream error means the stream will never call back again
/// and must be rebuilt on the device's new configuration.
///
/// `StreamInvalidated` is what `CoreAudio` reports as "Device sample rate
/// changed" — a Bluetooth headset switching between A2DP and hands-free.
/// `DeviceNotAvailable` is a device that went away; a rebuild either finds it
/// back or fails, and the failure is then reported rather than swallowed.
/// Everything else (an xrun, an overload) leaves the stream running.
fn needs_rebuild(kind: cpal::ErrorKind) -> bool {
    matches!(
        kind,
        cpal::ErrorKind::StreamInvalidated | cpal::ErrorKind::DeviceNotAvailable
    )
}

#[cfg(feature = "device-audio")]
/// Handed to every stream build: the stream's error callback reports through
/// it, and a report that needs a rebuild wakes the worker that owns the
/// stream.
#[derive(Clone)]
struct LostSignal {
    tx: Sender<WorkerMsg>,
    generation: u64,
    /// "input" or "output", for the log line.
    label: &'static str,
}

#[cfg(feature = "device-audio")]
impl LostSignal {
    /// Called from cpal's error callback. Never blocks: an unbounded channel
    /// send, or a log line.
    fn report(&self, e: &cpal::Error) {
        if needs_rebuild(e.kind()) {
            let _ = self.tx.send(WorkerMsg::DeviceLost {
                generation: self.generation,
                reason: e.to_string(),
            });
        } else {
            tracing::warn!(target: "astar_audio", "cpal {} stream error: {e}", self.label);
        }
    }
}

#[cfg(feature = "device-audio")]
/// The two things the worker does to a running stream. A seam so the worker's
/// recovery can be tested with a fake stream; `cpal::Stream` is the real one.
trait LiveStream {
    fn play(&self) -> Result<(), AudioError>;
    fn pause(&self) -> Result<(), AudioError>;
}

#[cfg(feature = "device-audio")]
impl LiveStream for cpal::Stream {
    fn play(&self) -> Result<(), AudioError> {
        StreamTrait::play(self).map_err(|e| AudioError::StreamControl(e.to_string()))
    }
    fn pause(&self) -> Result<(), AudioError> {
        StreamTrait::pause(self).map_err(|e| AudioError::StreamControl(e.to_string()))
    }
}

#[cfg(feature = "device-audio")]
/// Builds a stream on the device's CURRENT default configuration, over the
/// same sink or source every time. Called once to open the stream and again
/// on each rebuild, so a rebuilt stream gets fresh resampler and conversion
/// state for the new rate while the call it feeds carries on untouched.
trait StreamFactory {
    type Stream: LiveStream;
    fn build(&mut self, lost: LostSignal) -> Result<Self::Stream, AudioError>;
}

#[cfg(feature = "device-audio")]
/// How hard a worker tries to rebuild a lost stream before reporting it.
#[derive(Debug, Clone, Copy)]
struct RetryPolicy {
    attempts: u32,
    backoff: Duration,
}

#[cfg(feature = "device-audio")]
impl RetryPolicy {
    /// Five tries a fifth of a second apart: long enough for a headset's
    /// profile switch to settle, short enough that a gone device is reported
    /// within about a second.
    const DEFAULT: Self = Self {
        attempts: 5,
        backoff: Duration::from_millis(200),
    };
}

#[cfg(feature = "device-audio")]
/// What happened while a worker waited out a rebuild backoff.
enum Waited {
    /// Keep trying.
    Retry,
    /// The handle asked to stop (or is gone): leave the worker.
    Stop,
}

#[cfg(feature = "device-audio")]
/// The state a stream worker keeps between messages.
struct Worker<F: StreamFactory> {
    factory: F,
    label: &'static str,
    tx: Sender<WorkerMsg>,
    stream: Option<F::Stream>,
    generation: u64,
    /// What the handle last asked for, so a rebuilt stream comes back paused
    /// if it was paused.
    paused: bool,
    retry: RetryPolicy,
    failure: Arc<std::sync::Mutex<Option<String>>>,
}

#[cfg(feature = "device-audio")]
impl<F: StreamFactory> Worker<F> {
    fn build(&mut self) -> Result<F::Stream, AudioError> {
        self.generation += 1;
        let lost = LostSignal {
            tx: self.tx.clone(),
            generation: self.generation,
            label: self.label,
        };
        self.factory.build(lost)
    }

    /// Answer a control op. `false` once the worker should stop.
    fn control(&mut self, ctl: &Ctl, reply: &CtlReply) -> bool {
        let res = match ctl {
            Ctl::Pause => {
                self.paused = true;
                self.stream.as_ref().map_or(Ok(()), LiveStream::pause)
            }
            Ctl::Resume => {
                self.paused = false;
                match self.stream.as_ref() {
                    Some(s) => s.play(),
                    None => Err(AudioError::StreamControl(format!(
                        "{} stream stopped and could not be restarted",
                        self.label
                    ))),
                }
            }
            Ctl::Stop => {
                // Pause first: on macOS/CoreAudio, dropping a cpal stream
                // alone can leave the device running (it keeps
                // capturing/playing). Pausing stops the device before the
                // stream is dropped.
                if let Some(s) = self.stream.as_ref() {
                    let _ = s.pause();
                }
                Ok(())
            }
        };
        let _ = reply.send(res);
        !matches!(ctl, Ctl::Stop)
    }

    /// Wait out one backoff, still answering the handle. Device-loss reports
    /// that arrive meanwhile are stale: a rebuild is already under way.
    fn wait(&mut self, rx: &Receiver<WorkerMsg>) -> Waited {
        let until = std::time::Instant::now() + self.retry.backoff;
        loop {
            let left = until.saturating_duration_since(std::time::Instant::now());
            match rx.recv_timeout(left) {
                Ok(WorkerMsg::Ctl(ctl, reply)) => {
                    if !self.control(&ctl, &reply) {
                        return Waited::Stop;
                    }
                }
                Ok(WorkerMsg::DeviceLost { .. }) => {}
                Err(RecvTimeoutError::Timeout) => return Waited::Retry,
                Err(RecvTimeoutError::Disconnected) => return Waited::Stop,
            }
        }
    }

    /// Replace a stream whose device changed under it. Returns `false` if the
    /// handle asked to stop meanwhile.
    fn rebuild(&mut self, rx: &Receiver<WorkerMsg>, reason: &str) -> bool {
        tracing::info!(
            target: "astar_audio",
            "{} stream lost ({reason}); rebuilding it on the device's new format",
            self.label
        );
        // Drop the dead stream before building its replacement: CoreAudio
        // will not hand out the device twice.
        if let Some(old) = self.stream.take() {
            let _ = old.pause();
            drop(old);
        }
        let mut last = String::new();
        for attempt in 1..=self.retry.attempts {
            match self.build() {
                Ok(s) => match if self.paused { Ok(()) } else { s.play() } {
                    Ok(()) => {
                        tracing::info!(
                            target: "astar_audio",
                            "{} stream rebuilt (attempt {attempt})",
                            self.label
                        );
                        self.stream = Some(s);
                        return true;
                    }
                    Err(e) => last = e.to_string(),
                },
                Err(e) => last = e.to_string(),
            }
            tracing::warn!(
                target: "astar_audio",
                "{} stream rebuild attempt {attempt} of {} failed: {last}",
                self.label,
                self.retry.attempts
            );
            if attempt < self.retry.attempts && matches!(self.wait(rx), Waited::Stop) {
                return false;
            }
        }
        tracing::warn!(
            target: "astar_audio",
            "{} stream stopped: could not rebuild it ({last})",
            self.label
        );
        if let Ok(mut slot) = self.failure.lock() {
            *slot = Some(last);
        }
        true
    }

    /// Service messages until told to stop, rebuilding on device loss.
    fn run(&mut self, rx: &Receiver<WorkerMsg>) {
        while let Ok(msg) = rx.recv() {
            match msg {
                WorkerMsg::Ctl(ctl, reply) => {
                    if !self.control(&ctl, &reply) {
                        break;
                    }
                }
                WorkerMsg::DeviceLost { generation, reason } => {
                    let current = generation == self.generation && self.stream.is_some();
                    if current && !self.rebuild(rx, &reason) {
                        break;
                    }
                }
            }
        }
        // Drop the stream EXPLICITLY, before the caller signals `done`: on a
        // removed device this drop is itself a CoreAudio call that can block,
        // and the whole point of `done` is that it is only sent once nothing
        // is left that could (iax-8d21).
        drop(self.stream.take());
    }
}

#[cfg(feature = "device-audio")]
/// Spawn a stream-owning worker thread, build the first stream on it, and
/// hand back its handle once it is playing.
///
/// `F` must be `Send` because it moves to the worker; the stream it builds
/// never leaves that thread (cpal streams are `!Send` on some hosts).
fn spawn_worker<F>(
    factory: F,
    label: &'static str,
    retry: RetryPolicy,
) -> Result<Box<dyn StreamHandle>, AudioError>
where
    F: StreamFactory + Send + 'static,
{
    let (tx, rx) = channel::<WorkerMsg>();
    let (init_tx, init_rx) = channel::<Result<(), AudioError>>();
    // Signalled by the thread once the cpal stream is paused AND dropped, so
    // `join_before` knows when joining is safe (iax-8d21).
    let (done_tx, done_rx) = channel::<()>();
    let failure = Arc::new(std::sync::Mutex::new(None));

    let worker_tx = tx.clone();
    let worker_failure = Arc::clone(&failure);
    let join = std::thread::Builder::new()
        .name(format!("astar-audio-{label}"))
        .spawn(move || {
            let mut worker = Worker {
                factory,
                label,
                tx: worker_tx,
                stream: None,
                generation: 0,
                paused: false,
                retry,
                failure: worker_failure,
            };
            let stream = match worker.build() {
                Ok(s) => s,
                Err(e) => {
                    let _ = init_tx.send(Err(e));
                    return;
                }
            };
            if let Err(e) = stream.play() {
                let _ = init_tx.send(Err(e));
                return;
            }
            worker.stream = Some(stream);
            let _ = init_tx.send(Ok(()));
            worker.run(&rx);
            let _ = done_tx.send(());
        })
        .map_err(|e| AudioError::BuildStream(format!("thread spawn: {e}")))?;

    // Bounded (iax-8d21): a device that disappeared mid-open never reports
    // back, and this wait is on the caller's thread — unbounded, it is a dial
    // that never returns and a Quit that never completes.
    match init_rx.recv_timeout(BUILD_TIMEOUT) {
        Ok(Ok(())) => Ok(Box::new(CpalStreamHandle {
            tx,
            join: Some(join),
            done: done_rx,
            failure,
        })),
        Ok(Err(e)) => {
            join_before(join, &done_rx, SHUTDOWN_TIMEOUT);
            Err(e)
        }
        Err(RecvTimeoutError::Timeout) => {
            join_before(join, &done_rx, SHUTDOWN_TIMEOUT);
            Err(AudioError::BuildStream(
                "audio device did not open within the timeout (disabled) — it was most likely \
                 unplugged"
                    .into(),
            ))
        }
        Err(RecvTimeoutError::Disconnected) => {
            join_before(join, &done_rx, SHUTDOWN_TIMEOUT);
            Err(AudioError::BuildStream("init channel closed".into()))
        }
    }
}

#[cfg(feature = "device-audio")]
/// Builds cpal capture streams for one device over one shared sink.
struct InputFactory {
    dev: cpal::Device,
    /// For the log line when the device offers no 48 kHz.
    name: String,
    target_rate: u32,
    target_channels: u16,
    /// Shared with every stream this factory builds, so a rebuilt stream
    /// feeds the same sink. Only one stream exists at a time, so the
    /// callback's `try_lock` never contends.
    sink: Arc<std::sync::Mutex<Box<dyn InputSink>>>,
    overruns: Arc<AtomicU64>,
}

#[cfg(feature = "device-audio")]
impl StreamFactory for InputFactory {
    type Stream = cpal::Stream;

    fn build(&mut self, lost: LostSignal) -> Result<cpal::Stream, AudioError> {
        let dev = &self.dev;
        let supported = dev
            .default_input_config()
            .map_err(|e| AudioError::BuildStream(e.to_string()))?;
        let device_channels = supported.channels();
        let sample_format = supported.sample_format();

        // Prefer 48 kHz over whatever the device calls its default: many
        // devices default to 44.1 and support 48 anyway, and the choice is
        // free — one enumeration at open, nothing per callback. Only ranges
        // that keep the default's channel count and sample format count,
        // since the callback is built around both.
        let ranges: Vec<(u32, u32)> = dev
            .supported_input_configs()
            .map(|it| {
                it.filter(|r| r.channels() == device_channels && r.sample_format() == sample_format)
                    .map(|r| (r.min_sample_rate(), r.max_sample_rate()))
                    .collect()
            })
            .unwrap_or_default();
        let device_rate =
            choose_capture_rate(&ranges, PREFERRED_CAPTURE_RATE, supported.sample_rate());
        let capability = CaptureCapability::at(device_rate);
        if !capability.full_band {
            tracing::info!(
                target: "astar_audio",
                device = %self.name,
                device_rate,
                "capture device does not offer 48 kHz; full-band stages will not run"
            );
        }

        let target_rate = self.target_rate;
        let target_channels = self.target_channels;
        // Build cpal stream config at the device's native rate; we resample
        // inside the callback if needed.
        let cpal_cfg = CpalConfig {
            channels: device_channels,
            sample_rate: device_rate,
            buffer_size: BufferSize::Default,
        };

        // Fresh per-stream state: a rebuilt stream may run at another rate.
        let mut resampler = if device_rate == target_rate {
            None
        } else {
            Some(AntiAliasResampler::new(device_rate, target_rate)?)
        };
        // Scratch buffer for mono-downmixed device samples (before
        // resampling). We size lazily on first callback.
        let mut mono = Vec::<f32>::new();
        // Output buffer drained from the resampler each callback.
        let mut resampled = Vec::<f32>::new();
        // TX instrumentation (iax-5530): watch for dropped capture buffers,
        // counting each into the shared `overruns` cell (iax-9e55).
        let mut gap_watch = CaptureGapWatch::new(device_rate, Arc::clone(&self.overruns));
        let sink = Arc::clone(&self.sink);
        let err_fn = move |e: cpal::Error| lost.report(&e);

        match sample_format {
            SampleFormat::F32 => dev
                .build_input_stream(
                    cpal_cfg,
                    move |data: &[f32], info: &cpal::InputCallbackInfo| {
                        gap_watch.check(info, data.len() / device_channels.max(1) as usize);
                        let Ok(mut sink) = sink.try_lock() else {
                            return;
                        };
                        process_input(
                            data,
                            device_channels,
                            target_channels,
                            device_rate,
                            resampler.as_mut(),
                            &mut mono,
                            &mut resampled,
                            &mut **sink,
                        );
                    },
                    err_fn,
                    None,
                )
                .map_err(|e| AudioError::BuildStream(e.to_string())),
            SampleFormat::I16 => dev
                .build_input_stream(
                    cpal_cfg,
                    move |data: &[i16], info: &cpal::InputCallbackInfo| {
                        gap_watch.check(info, data.len() / device_channels.max(1) as usize);
                        let Ok(mut sink) = sink.try_lock() else {
                            return;
                        };
                        // Convert i16 -> f32 into a scratch then process.
                        mono.clear();
                        for &s in data {
                            mono.push(f32::from(s) / f32::from(i16::MAX));
                        }
                        let m = mono.clone();
                        process_input(
                            &m,
                            device_channels,
                            target_channels,
                            device_rate,
                            resampler.as_mut(),
                            &mut mono,
                            &mut resampled,
                            &mut **sink,
                        );
                    },
                    err_fn,
                    None,
                )
                .map_err(|e| AudioError::BuildStream(e.to_string())),
            SampleFormat::U16 => dev
                .build_input_stream(
                    cpal_cfg,
                    move |data: &[u16], info: &cpal::InputCallbackInfo| {
                        gap_watch.check(info, data.len() / device_channels.max(1) as usize);
                        let Ok(mut sink) = sink.try_lock() else {
                            return;
                        };
                        mono.clear();
                        for &s in data {
                            let v = (f32::from(s) - f32::from(i16::MAX)) / f32::from(i16::MAX);
                            mono.push(v);
                        }
                        let m = mono.clone();
                        process_input(
                            &m,
                            device_channels,
                            target_channels,
                            device_rate,
                            resampler.as_mut(),
                            &mut mono,
                            &mut resampled,
                            &mut **sink,
                        );
                    },
                    err_fn,
                    None,
                )
                .map_err(|e| AudioError::BuildStream(e.to_string())),
            other => Err(AudioError::BuildStream(format!(
                "unsupported sample format {other:?}"
            ))),
        }
    }
}

#[cfg(feature = "device-audio")]
/// Detects dropped capture buffers (overruns) by watching the gap between
/// consecutive callbacks' capture timestamps (iax-5530). When the OS drops an
/// input buffer under load, the next callback's capture instant jumps further
/// ahead than the previous buffer's duration — a real hole in the captured PCM,
/// the lead suspect for intermittent choppy TX. Logs a warning on
/// `target = "astar_iax::tx_audio"` only when a drop is detected (no per-callback
/// overhead beyond one instant compare).
struct CaptureGapWatch {
    rate: u32,
    prev_capture: Option<cpal::StreamInstant>,
    prev_frames: usize,
    /// Shared cumulative overrun counter, bumped once per detected drop and
    /// surfaced in the snapshot as `tx_capture_overruns` (iax-9e55). A plain
    /// `u64` health counter, credential-free.
    overruns: Arc<AtomicU64>,
}

#[cfg(feature = "device-audio")]
impl CaptureGapWatch {
    fn new(rate: u32, overruns: Arc<AtomicU64>) -> Self {
        Self {
            rate,
            prev_capture: None,
            prev_frames: 0,
            overruns,
        }
    }

    #[allow(clippy::cast_precision_loss, clippy::cast_possible_truncation)]
    fn check(&mut self, info: &cpal::InputCallbackInfo, frames: usize) {
        let cap = info.timestamp().capture;
        // Swap in this callback's state first, so every early-return path leaves
        // the watch ready for the next callback.
        let prev_frames = std::mem::replace(&mut self.prev_frames, frames);
        let Some(prev) = self.prev_capture.replace(cap) else {
            return;
        };
        if prev_frames == 0 {
            return;
        }
        // 0.18's `duration_since` saturates to zero on a non-monotonic
        // timestamp; `checked_duration_since` is the one that still reports
        // it, and a zero gap here would read as "no overrun" rather than
        // "don't know".
        let Some(gap) = cap.checked_duration_since(prev) else {
            return;
        };
        // Expected gap = the previous buffer's duration; excess ⇒ dropped buffers.
        let expected = Duration::from_secs_f64(prev_frames as f64 / f64::from(self.rate.max(1)));
        let excess = gap.saturating_sub(expected);
        // A dropped buffer adds ~one buffer's worth (>= ~5 ms at 48 kHz / 256
        // frames); 5 ms slack ignores normal scheduling jitter.
        if excess >= Duration::from_millis(5) {
            self.overruns.fetch_add(1, Ordering::Relaxed);
            tracing::warn!(
                target: "astar_iax::tx_audio",
                dropped_ms = excess.as_millis() as u64,
                "capture overrun: input buffer(s) dropped (gap in mic PCM)"
            );
        }
    }
}

/// Process one cpal input callback: downmix to mono, meter, run the sink's
/// device-rate stage, optionally resample, and deliver to the sink.
// One argument over clippy's threshold, and the alternative — bundling the
// scratch buffers into a struct — would hide which of them the callback
// reuses, which is the whole reason they are parameters.
#[allow(clippy::too_many_arguments)]
fn process_input(
    data: &[f32],
    device_channels: u16,
    target_channels: u16,
    device_rate: u32,
    resampler: Option<&mut AntiAliasResampler>,
    mono: &mut Vec<f32>,
    resampled: &mut Vec<f32>,
    sink: &mut dyn InputSink,
) {
    let meter = peak(data);

    // Downmix to mono (target_channels == 1 in the IAX2 case). If the
    // caller asked for more than 1 channel we just take channel 0 as a
    // simple stub — voice doesn't need anything fancier here.
    mono.clear();
    let dc = device_channels.max(1) as usize;
    if dc == 1 {
        mono.extend_from_slice(data);
    } else {
        // Average across device channels for mono output.
        for frame in data.chunks_exact(dc) {
            let sum: f32 = frame.iter().sum();
            mono.push(sum / dc as f32);
        }
    }

    // Device-rate DSP, before decimation. May replace `mono` entirely.
    sink.device_rate_stage(mono, device_rate);

    let samples_to_deliver: &[f32] = if let Some(r) = resampler {
        let _ = r.push(mono);
        resampled.clear();
        // Drain everything currently buffered.
        let avail = r.drain_all();
        resampled.extend_from_slice(&avail);
        resampled
    } else {
        mono
    };

    if target_channels <= 1 {
        sink.write(samples_to_deliver, meter);
    } else {
        // Duplicate the mono stream across `target_channels`. Rare path.
        let mut buf = Vec::with_capacity(samples_to_deliver.len() * target_channels as usize);
        for &s in samples_to_deliver {
            for _ in 0..target_channels {
                buf.push(s);
            }
        }
        sink.write(&buf, meter);
    }
}

#[cfg(feature = "device-audio")]
/// Builds cpal playback streams for one device over one shared source.
struct OutputFactory {
    dev: cpal::Device,
    target_rate: u32,
    target_channels: u16,
    /// Shared with every stream this factory builds, so a rebuilt stream
    /// plays the same mix. Only one stream exists at a time, so the
    /// callback's `try_lock` never contends.
    source: Arc<std::sync::Mutex<Box<dyn OutputSource>>>,
}

#[cfg(feature = "device-audio")]
impl StreamFactory for OutputFactory {
    type Stream = cpal::Stream;

    fn build(&mut self, lost: LostSignal) -> Result<cpal::Stream, AudioError> {
        let dev = &self.dev;
        let supported = dev
            .default_output_config()
            .map_err(|e| AudioError::BuildStream(e.to_string()))?;
        let device_rate = supported.sample_rate();
        let device_channels = supported.channels();
        let sample_format = supported.sample_format();
        let target_rate = self.target_rate;
        let target_channels = self.target_channels;

        let cpal_cfg = CpalConfig {
            channels: device_channels,
            sample_rate: device_rate,
            buffer_size: BufferSize::Default,
        };

        // Output direction: source emits target_rate; we resample up to
        // device_rate. Fresh per stream: a rebuilt one may run at another
        // rate.
        let mut resampler = if device_rate == target_rate {
            None
        } else {
            Some(AntiAliasResampler::new(target_rate, device_rate)?)
        };
        // Scratch buffer for mono samples pulled from `source` at
        // target_rate.
        let mut src_buf = Vec::<f32>::new();
        // Scratch buffer for samples after resampling, at device_rate.
        let mut up_buf = Vec::<f32>::new();
        // Residual: device-rate mono samples that we couldn't fit into the
        // previous callback (because device_channels > 1 or because the
        // resampler produced more than we needed). Drained first.
        let mut residual = std::collections::VecDeque::<f32>::new();
        let source = Arc::clone(&self.source);
        let err_fn = move |e: cpal::Error| lost.report(&e);

        match sample_format {
            SampleFormat::F32 => dev
                .build_output_stream(
                    cpal_cfg,
                    move |data: &mut [f32], _| {
                        let Ok(mut source) = source.try_lock() else {
                            data.fill(0.0);
                            return;
                        };
                        fill_output(
                            data,
                            device_channels,
                            target_channels,
                            device_rate,
                            target_rate,
                            resampler.as_mut(),
                            &mut src_buf,
                            &mut up_buf,
                            &mut residual,
                            &mut **source,
                        );
                    },
                    err_fn,
                    None,
                )
                .map_err(|e| AudioError::BuildStream(e.to_string())),
            SampleFormat::I16 => dev
                .build_output_stream(
                    cpal_cfg,
                    move |data: &mut [i16], _| {
                        let Ok(mut source) = source.try_lock() else {
                            data.fill(0);
                            return;
                        };
                        let mut tmp = vec![0.0_f32; data.len()];
                        fill_output(
                            &mut tmp,
                            device_channels,
                            target_channels,
                            device_rate,
                            target_rate,
                            resampler.as_mut(),
                            &mut src_buf,
                            &mut up_buf,
                            &mut residual,
                            &mut **source,
                        );
                        for (d, s) in data.iter_mut().zip(tmp.iter()) {
                            *d = (s.clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i16;
                        }
                    },
                    err_fn,
                    None,
                )
                .map_err(|e| AudioError::BuildStream(e.to_string())),
            other => Err(AudioError::BuildStream(format!(
                "unsupported sample format {other:?}"
            ))),
        }
    }
}

/// Fill a cpal output buffer: pull mono samples at `target_rate`, resample
/// up to `device_rate`, expand across device channels, meter, and write.
#[allow(clippy::too_many_arguments)]
fn fill_output(
    out: &mut [f32],
    device_channels: u16,
    _target_channels: u16,
    device_rate: u32,
    target_rate: u32,
    mut resampler: Option<&mut AntiAliasResampler>,
    src_buf: &mut Vec<f32>,
    _up_buf: &mut Vec<f32>,
    residual: &mut std::collections::VecDeque<f32>,
    source: &mut dyn OutputSource,
) {
    let dc = device_channels.max(1) as usize;
    let frames_needed = out.len() / dc;

    // Drain residual mono frames first.
    let mut produced_mono = Vec::<f32>::with_capacity(frames_needed);
    while produced_mono.len() < frames_needed {
        if let Some(s) = residual.pop_front() {
            produced_mono.push(s);
            continue;
        }
        // Need more mono samples. Estimate how many source samples we need
        // at target_rate to yield `frames_needed - produced_mono.len()`
        // device-rate samples. Conservative: ask for enough to cover one
        // chunk plus headroom.
        let remaining_device = frames_needed - produced_mono.len();
        let request_src = if resampler.is_some() {
            // src_samples = device_samples * target_rate / device_rate
            ((remaining_device as u64 * u64::from(target_rate)) / u64::from(device_rate).max(1))
                as usize
                + 512
        } else {
            remaining_device
        };
        src_buf.clear();
        src_buf.resize(request_src, 0.0);
        let n = source.read(src_buf);
        // Feed downstream ONLY the `n` samples actually read — never the
        // zero padding. Pushing the padded tail stitched fabricated silence
        // between real network chunks (voice trickles in 20 ms pieces while
        // the request carries +512 headroom), which made received audio
        // sound robotic (iax-0b3f). True underruns pad the OUTPUT below.
        if let Some(r) = resampler.as_deref_mut() {
            let _ = r.push(&src_buf[..n]);
            let avail = r.drain_all();
            for s in avail {
                if produced_mono.len() < frames_needed {
                    produced_mono.push(s);
                } else {
                    residual.push_back(s);
                }
            }
        } else {
            for &s in &src_buf[..n] {
                if produced_mono.len() < frames_needed {
                    produced_mono.push(s);
                } else {
                    residual.push_back(s);
                }
            }
        }
        // Source dry (n == 0): a genuine underrun. Pad the OUTPUT tail with
        // silence and stop — this is the only place silence may enter, and it
        // never lands between real samples. While n > 0 keep looping: the
        // resampler may be holding a partial chunk (< 256 buffered) that the
        // next read tops up, so bailing early here would fabricate a silent
        // callback with real audio still queued. Termination is guaranteed —
        // every n > 0 read drains the source toward n == 0.
        if n == 0 {
            source.played_silence(frames_needed - produced_mono.len(), device_rate);
            produced_mono.resize(frames_needed, 0.0);
            break;
        }
    }

    // Expand mono → device_channels into `out`.
    for (i, frame) in out.chunks_exact_mut(dc).enumerate() {
        let s = produced_mono.get(i).copied().unwrap_or(0.0);
        for slot in frame.iter_mut() {
            *slot = s;
        }
    }
    // Any leftover slots (when out.len() isn't a multiple of dc) → silence.
    let used = (out.len() / dc) * dc;
    for v in out.iter_mut().skip(used) {
        *v = 0.0;
    }

    let level = peak(out);
    source.meter(level);
}

/// Test-only backend + control surface mirroring `astar-iax`'s
/// `test_support::NullBackend`, exposed to the in-crate `router` tests
/// (iax-42e9 phase 1) AND the crate's integration tests. Returns
/// `in:test` / `out:test` devices and no-op stream handles, and holds the
/// most-recently opened input sink so a test can drive it via `push_mic`.
/// Exposed publicly under the `test-backend` feature so `tests/*.rs` (which
/// compile against the crate as an external dependency) can construct a
/// hardware-free router.
#[cfg(any(test, feature = "test-backend"))]
pub mod test_support_router {
    use std::sync::{Arc, Mutex};

    use crate::device::{DeviceId, DeviceInfo, Direction};
    use crate::error::AudioError;
    use crate::stream::{AudioBackend, InputSink, OutputSource, StreamConfig, StreamHandle};

    #[derive(Default)]
    struct Shared {
        sink: Option<Box<dyn InputSink>>,
        source: Option<Box<dyn OutputSource>>,
    }

    /// Test backend: returns `in:test`/`out:test` and stashes the opened sink
    /// and output source.
    pub struct NullBackend(Arc<Mutex<Shared>>);

    /// Cloneable control surface that survives the backend being moved into
    /// the router; mirrors `astar-iax`'s `NullControls`. `push_mic` drives the
    /// stashed sink, which is how the router's input path is exercised once the
    /// backend is owned by the router. Unit-test-only (the integration tests
    /// don't drive the sink directly).
    #[cfg(test)]
    #[derive(Clone)]
    pub(crate) struct NullControls(Arc<Mutex<Shared>>);

    impl NullBackend {
        /// Construct the backend plus a cloneable control handle.
        #[must_use]
        pub fn new() -> Self {
            Self(Arc::new(Mutex::new(Shared::default())))
        }
        /// Construct the backend plus a cloneable control handle so a test can
        /// `push_mic` after the backend has been moved into the router.
        #[cfg(test)]
        pub(crate) fn with_controls() -> (Self, NullControls) {
            let s = Arc::new(Mutex::new(Shared::default()));
            (Self(Arc::clone(&s)), NullControls(s))
        }
    }

    impl Default for NullBackend {
        fn default() -> Self {
            Self::new()
        }
    }

    #[cfg(test)]
    impl NullControls {
        /// Drive the router's most-recently opened input sink with `samples`,
        /// as the cpal capture callback would.
        pub(crate) fn push_mic(&self, samples: &[f32]) {
            let mut g = self.0.lock().unwrap();
            if let Some(mut sink) = g.sink.take() {
                drop(g);
                sink.write(samples, 0.0);
                self.0.lock().unwrap().sink = Some(sink);
            }
        }

        /// Read `n` samples from the router's most-recently opened output
        /// source, as the cpal playback callback would. Empty if none is open.
        pub(crate) fn pull_output(&self, n: usize) -> Vec<f32> {
            let mut g = self.0.lock().unwrap();
            let Some(mut source) = g.source.take() else {
                return Vec::new();
            };
            drop(g);
            let mut out = vec![0.0_f32; n];
            source.read(&mut out);
            self.0.lock().unwrap().source = Some(source);
            out
        }
    }

    struct NullHandle;
    impl StreamHandle for NullHandle {
        fn stop(self: Box<Self>) {}
        fn pause(&self) -> Result<(), AudioError> {
            Ok(())
        }
        fn resume(&self) -> Result<(), AudioError> {
            Ok(())
        }
    }

    fn dev(dir: Direction, tag: &str) -> DeviceInfo {
        DeviceInfo {
            id: DeviceId::new(tag.to_string()),
            name: tag.to_string(),
            direction: dir,
            channels: 1,
            native_sample_rates: vec![8_000],
        }
    }

    impl AudioBackend for NullBackend {
        fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError> {
            Ok(vec![
                dev(Direction::Input, "in:test"),
                dev(Direction::Output, "out:test"),
            ])
        }
        fn default_input(&self) -> Option<DeviceInfo> {
            Some(dev(Direction::Input, "in:test"))
        }
        fn default_output(&self) -> Option<DeviceInfo> {
            Some(dev(Direction::Output, "out:test"))
        }
        fn open_input(
            &self,
            _d: &DeviceInfo,
            _c: StreamConfig,
            sink: Box<dyn InputSink>,
            _overruns: std::sync::Arc<std::sync::atomic::AtomicU64>,
        ) -> Result<Box<dyn StreamHandle>, AudioError> {
            self.0.lock().unwrap().sink = Some(sink);
            Ok(Box::new(NullHandle))
        }
        fn open_output(
            &self,
            _d: &DeviceInfo,
            _c: StreamConfig,
            source: Box<dyn OutputSource>,
        ) -> Result<Box<dyn StreamHandle>, AudioError> {
            self.0.lock().unwrap().source = Some(source);
            Ok(Box::new(NullHandle))
        }
    }

    /// Multi-device test backend: returns two inputs (`in:a`, `in:b`) and one
    /// shared output (`out:shared`) plus no-op stream handles, so the N-lane
    /// router (iax-42e9 phase 2) can open two mics that share one speaker.
    /// Unit-test-only.
    #[cfg(test)]
    pub(crate) struct MultiNullBackend;

    #[cfg(test)]
    impl MultiNullBackend {
        pub(crate) fn new() -> Self {
            Self
        }
    }

    #[cfg(test)]
    impl AudioBackend for MultiNullBackend {
        fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError> {
            Ok(vec![
                dev(Direction::Input, "in:a"),
                dev(Direction::Input, "in:b"),
                dev(Direction::Output, "out:shared"),
            ])
        }
        fn default_input(&self) -> Option<DeviceInfo> {
            Some(dev(Direction::Input, "in:a"))
        }
        fn default_output(&self) -> Option<DeviceInfo> {
            Some(dev(Direction::Output, "out:shared"))
        }
        fn open_input(
            &self,
            _d: &DeviceInfo,
            _c: StreamConfig,
            _sink: Box<dyn InputSink>,
            _overruns: std::sync::Arc<std::sync::atomic::AtomicU64>,
        ) -> Result<Box<dyn StreamHandle>, AudioError> {
            Ok(Box::new(NullHandle))
        }
        fn open_output(
            &self,
            _d: &DeviceInfo,
            _c: StreamConfig,
            _s: Box<dyn OutputSource>,
        ) -> Result<Box<dyn StreamHandle>, AudioError> {
            Ok(Box::new(NullHandle))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    /// Confirm trait objects are constructible — i.e., the traits are
    /// dyn-compatible / object-safe.
    #[test]
    fn traits_are_object_safe() {
        struct NullSink;
        impl InputSink for NullSink {
            fn write(&mut self, _samples: &[f32], _meter: f32) {}
        }
        struct NullSrc;
        impl OutputSource for NullSrc {
            fn read(&mut self, out: &mut [f32]) -> usize {
                for v in out.iter_mut() {
                    *v = 0.0;
                }
                out.len()
            }
        }
        let _: Box<dyn InputSink> = Box::new(NullSink);
        let _: Box<dyn OutputSource> = Box::new(NullSrc);
        let _: Box<dyn AudioBackend> = Box::new(CpalBackend::new());
    }

    /// Verify the input pipeline does the right thing without touching
    /// cpal: feeds device-rate mono samples through `process_input` and
    /// checks the sink receives target-rate samples + a meter reading.
    #[test]
    fn process_input_resamples_and_meters() {
        #[derive(Default)]
        struct CaptureSink {
            samples: Arc<Mutex<Vec<f32>>>,
            last_meter: Arc<Mutex<f32>>,
        }
        impl InputSink for CaptureSink {
            fn write(&mut self, samples: &[f32], meter: f32) {
                self.samples.lock().unwrap().extend_from_slice(samples);
                *self.last_meter.lock().unwrap() = meter;
            }
        }

        let sink = CaptureSink::default();
        let captured = Arc::clone(&sink.samples);
        let metered = Arc::clone(&sink.last_meter);
        let mut sink: Box<dyn InputSink> = Box::new(sink);

        let mut resampler = Some(AntiAliasResampler::new(48_000, 8_000).unwrap());
        let mut mono = Vec::new();
        let mut resampled = Vec::new();

        // 50 ms of 1 kHz tone @ 48 kHz, mono.
        let n = 48_000 / 20;
        let device: Vec<f32> = (0..n)
            .map(|i| (std::f32::consts::TAU * 1000.0 * i as f32 / 48_000.0).sin() * 0.5)
            .collect();

        process_input(
            &device,
            1,
            1,
            48_000,
            resampler.as_mut(),
            &mut mono,
            &mut resampled,
            sink.as_mut(),
        );

        let cap = captured.lock().unwrap();
        assert!(!cap.is_empty(), "sink received nothing");
        assert!(cap.iter().all(|v| v.is_finite()));
        let m = *metered.lock().unwrap();
        assert!(m > 0.4 && m <= 1.0, "meter out of range: {m}");
    }

    /// The device-rate hook sees the post-downmix, pre-resample buffer at
    /// the DEVICE's rate — not the pipeline's (milestone 1 of
    /// `docs/design/noise-suppression.md`).
    ///
    /// Two stereo channels in at 48 kHz, an 8 kHz pipeline out: the hook
    /// must get exactly the mono frame count at full rate, and `write` must
    /// get the decimated stream. Anything that reads `data.len()` or the
    /// sink's own rate would pass one of those and fail the other.
    #[test]
    fn device_rate_stage_sees_mono_at_device_rate_before_resampling() {
        #[derive(Default)]
        struct Probe {
            hook_len: Arc<Mutex<usize>>,
            hook_rate: Arc<Mutex<u32>>,
            hook_first: Arc<Mutex<f32>>,
            written_len: Arc<Mutex<usize>>,
        }
        impl InputSink for Probe {
            fn write(&mut self, samples: &[f32], _meter: f32) {
                *self.written_len.lock().unwrap() = samples.len();
            }
            fn device_rate_stage(&mut self, samples: &mut Vec<f32>, device_rate: u32) {
                *self.hook_len.lock().unwrap() = samples.len();
                *self.hook_rate.lock().unwrap() = device_rate;
                *self.hook_first.lock().unwrap() = samples[0];
            }
        }

        let probe = Probe::default();
        let (hook_len, hook_rate, hook_first, written_len) = (
            Arc::clone(&probe.hook_len),
            Arc::clone(&probe.hook_rate),
            Arc::clone(&probe.hook_first),
            Arc::clone(&probe.written_len),
        );
        let mut sink: Box<dyn InputSink> = Box::new(probe);

        // 480 stereo frames = 960 interleaved samples. L and R differ so a
        // downmix that took channel 0 instead of averaging would be caught.
        let frames = 480;
        let device: Vec<f32> = (0..frames).flat_map(|_| [0.25_f32, 0.75]).collect();

        let mut resampler = Some(AntiAliasResampler::new(48_000, 8_000).unwrap());
        let (mut mono, mut resampled) = (Vec::new(), Vec::new());
        process_input(
            &device,
            2,
            1,
            48_000,
            resampler.as_mut(),
            &mut mono,
            &mut resampled,
            sink.as_mut(),
        );

        assert_eq!(
            *hook_len.lock().unwrap(),
            frames,
            "hook must see device-rate frames, not the interleaved length or the 8 kHz count"
        );
        assert_eq!(
            *hook_rate.lock().unwrap(),
            48_000,
            "hook must be told the device rate"
        );
        assert!(
            (*hook_first.lock().unwrap() - 0.5).abs() < 1e-6,
            "hook must see the averaged downmix, not channel 0"
        );
        let written = *written_len.lock().unwrap();
        assert!(
            written > 0 && written < frames / 2,
            "write must see the decimated stream (got {written} for {frames} device frames)"
        );
    }

    /// The 48 kHz preference (milestone 2 of
    /// `docs/design/noise-suppression.md`), across the three device classes
    /// that matter. Pure over advertised ranges, so it needs no hardware.
    #[test]
    fn capture_rate_prefers_48k_when_the_device_offers_it() {
        // 48-only: already there, nothing to choose.
        assert_eq!(
            choose_capture_rate(&[(48_000, 48_000)], 48_000, 48_000),
            48_000
        );

        // 44.1 default but 48 also advertised as a discrete range — the case
        // the preference exists for.
        assert_eq!(
            choose_capture_rate(&[(44_100, 44_100), (48_000, 48_000)], 48_000, 44_100),
            48_000,
            "must take 48 kHz over the device's 44.1 default"
        );

        // A continuous range spanning 48 kHz counts too; ALSA advertises
        // capture formats this way rather than as discrete points.
        assert_eq!(
            choose_capture_rate(&[(8_000, 96_000)], 48_000, 44_100),
            48_000,
            "a range covering 48 kHz offers 48 kHz"
        );

        // 44.1-only: keep the default, do not invent a rate the device
        // cannot produce.
        assert_eq!(
            choose_capture_rate(&[(44_100, 44_100)], 48_000, 44_100),
            44_100,
            "a 44.1-only device keeps 44.1"
        );

        // A host that reports nothing is the same case: fall back, silently
        // and correctly, rather than treating an empty list as permission.
        assert_eq!(choose_capture_rate(&[], 48_000, 44_100), 44_100);
    }

    /// The capability line is derived from the rate actually opened, not
    /// from what was asked for.
    #[test]
    fn capture_capability_reports_full_band_only_at_48k() {
        let ok = CaptureCapability::at(48_000);
        assert!(ok.full_band);
        assert_eq!(ok.device_rate, 48_000);

        for rate in [8_000, 16_000, 44_100, 96_000] {
            let cap = CaptureCapability::at(rate);
            assert!(
                !cap.full_band,
                "{rate} Hz is not full band for a 48 kHz stage"
            );
            assert_eq!(cap.device_rate, rate);
        }
    }

    /// Every `InputSink` DECORATOR must forward `device_rate_stage`.
    ///
    /// The default body does nothing, which is what makes the hook additive
    /// for leaf sinks — and a trap for wrappers: a decorator that inherits
    /// it silently swallows the stage for whatever it wraps, and the symptom
    /// is a noise-reduction toggle that does nothing, with nothing to see.
    /// Both wrappers in the tree (`MeteredInput` here, `MeteringSink` in
    /// astar-console) forward it; this pins the contract for the next one.
    #[test]
    fn an_input_sink_decorator_must_forward_the_device_rate_hook() {
        #[derive(Default)]
        struct Leaf(Arc<Mutex<u32>>);
        impl InputSink for Leaf {
            fn write(&mut self, _samples: &[f32], _meter: f32) {}
            fn device_rate_stage(&mut self, _samples: &mut Vec<f32>, device_rate: u32) {
                *self.0.lock().unwrap() = device_rate;
            }
        }
        /// Shaped exactly like `MeteredInput` / `MeteringSink`.
        struct Decorator(Box<dyn InputSink>);
        impl InputSink for Decorator {
            fn write(&mut self, samples: &[f32], meter: f32) {
                self.0.write(samples, meter);
            }
            fn device_rate_stage(&mut self, samples: &mut Vec<f32>, device_rate: u32) {
                self.0.device_rate_stage(samples, device_rate);
            }
        }

        let leaf = Leaf::default();
        let seen = Arc::clone(&leaf.0);
        let mut sink: Box<dyn InputSink> = Box::new(Decorator(Box::new(leaf)));
        let (mut mono, mut resampled) = (Vec::new(), Vec::new());
        process_input(
            &[0.1_f32; 64],
            1,
            1,
            48_000,
            None,
            &mut mono,
            &mut resampled,
            sink.as_mut(),
        );
        assert_eq!(
            *seen.lock().unwrap(),
            48_000,
            "the hook did not reach the wrapped sink — the decorator swallowed it"
        );
    }

    /// A sink that leaves `device_rate_stage` at its default body still
    /// works, and the audio reaching `write` is unchanged. This is what
    /// keeps the twenty-odd existing `InputSink` doubles compiling.
    #[test]
    fn default_device_rate_stage_is_a_no_op() {
        #[derive(Default)]
        struct Plain(Arc<Mutex<Vec<f32>>>);
        impl InputSink for Plain {
            fn write(&mut self, samples: &[f32], _meter: f32) {
                self.0.lock().unwrap().extend_from_slice(samples);
            }
        }
        let plain = Plain::default();
        let got = Arc::clone(&plain.0);
        let mut sink: Box<dyn InputSink> = Box::new(plain);

        let device: Vec<f32> = (0..256).map(|i| (i as f32 * 0.01).sin()).collect();
        let (mut mono, mut resampled) = (Vec::new(), Vec::new());
        // No resampler: device rate == pipeline rate, so `write` should see
        // the input verbatim through the default hook.
        process_input(
            &device,
            1,
            1,
            8_000,
            None,
            &mut mono,
            &mut resampled,
            sink.as_mut(),
        );
        assert_eq!(&*got.lock().unwrap(), &device);
    }

    /// Verify the output pipeline fills the cpal-side buffer to capacity
    /// even if the source provides fewer samples than requested.
    #[test]
    fn fill_output_pads_with_silence_when_starved() {
        struct EmptySrc;
        impl OutputSource for EmptySrc {
            fn read(&mut self, _out: &mut [f32]) -> usize {
                0
            }
        }
        let mut src: Box<dyn OutputSource> = Box::new(EmptySrc);
        let mut src_buf = Vec::new();
        let mut up_buf = Vec::new();
        let mut residual = std::collections::VecDeque::new();
        let mut out = vec![1.0_f32; 480]; // pre-fill to verify zeroing

        fill_output(
            &mut out,
            1,
            1,
            48_000,
            8_000,
            None,
            &mut src_buf,
            &mut up_buf,
            &mut residual,
            src.as_mut(),
        );
        assert!(out.iter().all(|v| *v == 0.0), "expected all-zero output");
    }

    /// Regression for iax-0b3f ("robotic" RX audio): network voice arrives in
    /// 160-sample (20 ms) chunks while `fill_output` requests with headroom.
    /// The unfilled padding must NEVER be fed into the stream as fabricated
    /// silence — with plenty of real audio queued (merely chunk-limited per
    /// read), the output across several callbacks must be (almost) free of
    /// exact-zero samples.
    #[test]
    fn fill_output_does_not_inject_padding_between_chunks() {
        /// Yields at most 160 samples of constant 0.5 per read call.
        struct ChunkedSrc {
            left: usize,
        }
        impl OutputSource for ChunkedSrc {
            fn read(&mut self, out: &mut [f32]) -> usize {
                let n = out.len().min(160).min(self.left);
                for v in out.iter_mut().take(n) {
                    *v = 0.5;
                }
                self.left -= n;
                n
            }
        }
        let mut src: Box<dyn OutputSource> = Box::new(ChunkedSrc { left: 8_000 });
        let mut resampler = AntiAliasResampler::new(8_000, 48_000).expect("resampler");
        let mut src_buf = Vec::new();
        let mut up_buf = Vec::new();
        let mut residual = std::collections::VecDeque::new();

        // Several device callbacks' worth of output (mono, 8 kHz → 48 kHz).
        let mut zeros = 0_usize;
        let mut total = 0_usize;
        for _ in 0..6 {
            let mut out = vec![9.9_f32; 512];
            fill_output(
                &mut out,
                1,
                1,
                48_000,
                8_000,
                Some(&mut resampler),
                &mut src_buf,
                &mut up_buf,
                &mut residual,
                src.as_mut(),
            );
            zeros += out.iter().filter(|s| **s == 0.0).count();
            total += out.len();
        }
        // Allow the resampler warm-up transient (measured 18 samples with the
        // former FastFixedIn-based Resampler1; measured 0 with the
        // AntiAliasResampler/SincFixedIn swap of iax-6945 — the sinc's
        // internal delay line only emits its first real output once the
        // 8 kHz source's first chunk has propagated through, and the source
        // here is non-zero from sample 0). Anything beyond this bound means
        // padding zeros leaked into the stream between real chunks (the
        // pre-fix behaviour measures in the thousands: ~2/3 of every
        // over-sized request was fabricated).
        assert!(
            zeros <= 64,
            "fabricated silence in the stream: {zeros} of {total} samples are exactly 0.0"
        );
    }

    /// Source that always emits a constant sample. Lets us verify the
    /// output mono → multi-channel expansion when the device wants stereo.
    #[test]
    fn fill_output_expands_mono_to_stereo() {
        struct ConstSrc(f32);
        impl OutputSource for ConstSrc {
            fn read(&mut self, out: &mut [f32]) -> usize {
                for v in out.iter_mut() {
                    *v = self.0;
                }
                out.len()
            }
        }
        let mut src: Box<dyn OutputSource> = Box::new(ConstSrc(0.25));
        let mut src_buf = Vec::new();
        let mut up_buf = Vec::new();
        let mut residual = std::collections::VecDeque::new();
        let mut out = vec![0.0_f32; 32 * 2]; // 32 stereo frames

        fill_output(
            &mut out,
            2,
            1,
            8_000, // no resampling — keep the math obvious
            8_000,
            None,
            &mut src_buf,
            &mut up_buf,
            &mut residual,
            src.as_mut(),
        );

        // Each pair should hold the same mono sample.
        for pair in out.as_chunks::<2>().0 {
            assert_eq!(pair[0], pair[1]);
            assert!((pair[0] - 0.25).abs() < 1e-6);
        }
    }
    // --- iax-8d21: no wait on a hot-unplugged device may be unbounded ---
    //
    // The bug these guard: every wait between the caller and the
    // stream-owning thread used `recv()`/`join()` with no timeout. When a USB
    // device (Rob's UCI150) was unplugged and replugged, the thread wedged
    // inside a CoreAudio call on the dead device and never answered — so
    // dialling never returned, and neither did Quit, because `Station`'s Drop
    // chain runs through the same waits. The application could only be killed.

    mod wedge_bounds {
        use super::super::{await_reply, join_before};
        use crate::error::AudioError;
        use std::sync::mpsc::channel;
        use std::time::{Duration, Instant};

        const SHORT: Duration = Duration::from_millis(150);

        #[test]
        fn await_reply_returns_the_threads_answer() {
            let (tx, rx) = channel::<Result<(), AudioError>>();
            tx.send(Ok(())).unwrap();
            assert!(await_reply(&rx, SHORT).is_ok());

            let (tx, rx) = channel::<Result<(), AudioError>>();
            tx.send(Err(AudioError::StreamControl("nope".into())))
                .unwrap();
            assert!(
                await_reply(&rx, SHORT).is_err(),
                "a real failure still surfaces"
            );
        }

        #[test]
        fn await_reply_gives_up_on_a_thread_that_never_answers() {
            // Hold the sender so the channel stays OPEN: this is the wedged
            // device, not a closed channel. Without a timeout this recv would
            // block forever — which is the hang.
            let (_held, rx) = channel::<Result<(), AudioError>>();
            let started = Instant::now();
            let err = await_reply(&rx, SHORT).expect_err("a silent thread must not block forever");
            assert!(
                started.elapsed() < SHORT * 8,
                "await_reply must return near its timeout, not hang (took {:?})",
                started.elapsed()
            );
            let msg = err.to_string();
            assert!(
                msg.contains("disabled"),
                "the operator needs to see a disabled device, not a generic failure: {msg}"
            );
        }

        #[test]
        fn await_reply_reports_a_closed_channel_distinctly() {
            let (tx, rx) = channel::<Result<(), AudioError>>();
            drop(tx);
            let msg = await_reply(&rx, SHORT)
                .expect_err("closed is still an error")
                .to_string();
            assert!(msg.contains("closed"), "got {msg}");
        }

        #[test]
        fn join_before_joins_a_thread_that_signalled_completion() {
            let (done_tx, done_rx) = channel::<()>();
            let h = std::thread::spawn(move || {
                let _ = done_tx.send(());
            });
            assert!(
                join_before(h, &done_rx, SHORT),
                "a healthy thread is joined normally"
            );
        }

        #[test]
        fn join_before_detaches_a_wedged_thread_instead_of_hanging() {
            // A thread that never signals — the CoreAudio wedge. Joining it
            // is what froze Quit; `join_before` must give up and detach.
            let (_held, done_rx) = channel::<()>();
            let h = std::thread::spawn(|| std::thread::sleep(Duration::from_secs(30)));
            let started = Instant::now();
            assert!(
                !join_before(h, &done_rx, SHORT),
                "a wedged thread must be reported as detached, not joined"
            );
            assert!(
                started.elapsed() < SHORT * 8,
                "join_before must return near its timeout, not wait out the thread (took {:?})",
                started.elapsed()
            );
        }
    }

    /// The stream worker's recovery, driven through its build seam: a fake
    /// factory stands in for cpal so a test can change the device's rate,
    /// deliver a stream error, and watch what the worker rebuilds.
    mod rebuild {
        use super::super::*;
        use std::sync::Mutex;
        use std::sync::atomic::AtomicU32;
        use std::time::Instant;

        /// What one fake build recorded.
        #[derive(Debug, Clone, PartialEq, Eq)]
        struct Built {
            /// The device rate the build read — the "new default config".
            rate: u32,
            /// Which shared source the stream was built over.
            source: usize,
        }

        /// A stream that only records whether it is playing.
        struct FakeStream {
            playing: Arc<Mutex<Vec<bool>>>,
        }

        impl LiveStream for FakeStream {
            fn play(&self) -> Result<(), AudioError> {
                self.playing.lock().unwrap().push(true);
                Ok(())
            }
            fn pause(&self) -> Result<(), AudioError> {
                self.playing.lock().unwrap().push(false);
                Ok(())
            }
        }

        /// Shared view of the fake device the test can steer and read.
        #[derive(Clone, Default)]
        struct Device {
            /// The rate the device's default config reports right now.
            rate: Arc<AtomicU32>,
            /// Builds after the first one fail while this is set.
            refuse_rebuilds: Arc<std::sync::atomic::AtomicBool>,
            /// Every build call, refused or not.
            attempts: Arc<AtomicU32>,
            built: Arc<Mutex<Vec<Built>>>,
            lost: Arc<Mutex<Option<LostSignal>>>,
            playing: Arc<Mutex<Vec<bool>>>,
        }

        struct FakeFactory {
            device: Device,
            /// Stands in for the `OutputSource` / `InputSink` the real
            /// factories own: every stream must be built over this one.
            source: Arc<()>,
        }

        impl StreamFactory for FakeFactory {
            type Stream = FakeStream;
            fn build(&mut self, lost: LostSignal) -> Result<FakeStream, AudioError> {
                self.device
                    .attempts
                    .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                let first = self.device.built.lock().unwrap().is_empty();
                if !first
                    && self
                        .device
                        .refuse_rebuilds
                        .load(std::sync::atomic::Ordering::SeqCst)
                {
                    return Err(AudioError::BuildStream("device is gone".into()));
                }
                self.device.built.lock().unwrap().push(Built {
                    rate: self.device.rate.load(std::sync::atomic::Ordering::SeqCst),
                    source: Arc::as_ptr(&self.source) as usize,
                });
                *self.device.lost.lock().unwrap() = Some(lost);
                Ok(FakeStream {
                    playing: Arc::clone(&self.device.playing),
                })
            }
        }

        const FAST: RetryPolicy = RetryPolicy {
            attempts: 3,
            backoff: Duration::from_millis(1),
        };

        fn start(device: &Device) -> (Box<dyn StreamHandle>, usize) {
            let source = Arc::new(());
            let id = Arc::as_ptr(&source) as usize;
            let factory = FakeFactory {
                device: device.clone(),
                source,
            };
            let handle = spawn_worker(factory, "test", FAST).expect("fake stream opens");
            (handle, id)
        }

        fn deliver(device: &Device, err: &cpal::Error) {
            device
                .lost
                .lock()
                .unwrap()
                .as_ref()
                .expect("a stream was built")
                .report(err);
        }

        fn rate_changed() -> cpal::Error {
            cpal::Error::with_message(
                cpal::ErrorKind::StreamInvalidated,
                "Device sample rate changed",
            )
        }

        #[test]
        fn a_rate_change_rebuilds_once_on_the_new_config_over_the_same_source() {
            let device = Device::default();
            device
                .rate
                .store(44_100, std::sync::atomic::Ordering::SeqCst);
            let (handle, source) = start(&device);

            // The headset's mic opened and it went hands-free.
            device
                .rate
                .store(16_000, std::sync::atomic::Ordering::SeqCst);
            deliver(&device, &rate_changed());
            // The worker handles messages in order, so once this pause is
            // answered the rebuild ahead of it has finished.
            handle.pause().expect("pause after a rebuild");

            assert_eq!(
                *device.built.lock().unwrap(),
                vec![
                    Built {
                        rate: 44_100,
                        source
                    },
                    Built {
                        rate: 16_000,
                        source
                    },
                ]
            );
            assert_eq!(handle.failure(), None);
            // Opened and played; the dead stream paused before it was
            // dropped; the rebuilt one played; then paused on request.
            assert_eq!(
                *device.playing.lock().unwrap(),
                vec![true, false, true, false]
            );
            handle.resume().expect("resume after a rebuild");
            assert_eq!(
                *device.playing.lock().unwrap(),
                vec![true, false, true, false, true]
            );
            handle.stop();
        }

        #[test]
        fn a_stream_rebuilt_while_paused_stays_paused() {
            let device = Device::default();
            let (handle, _) = start(&device);
            handle.pause().expect("pause");
            deliver(&device, &rate_changed());
            handle.pause().expect("pause again");
            assert_eq!(device.built.lock().unwrap().len(), 2);
            // Played once at open, then only ever paused (by the caller, by
            // the worker before dropping the dead stream, by the caller
            // again): the rebuilt stream must not start playing behind the
            // caller's back.
            assert_eq!(
                *device.playing.lock().unwrap(),
                vec![true, false, false, false]
            );
            handle.stop();
        }

        #[test]
        fn an_unplugged_device_rebuilds_too() {
            let device = Device::default();
            let (handle, _) = start(&device);
            deliver(
                &device,
                &cpal::Error::with_message(
                    cpal::ErrorKind::DeviceNotAvailable,
                    "Device disconnected",
                ),
            );
            handle.pause().expect("pause");
            assert_eq!(device.built.lock().unwrap().len(), 2);
            handle.stop();
        }

        #[test]
        fn an_xrun_does_not_rebuild() {
            let device = Device::default();
            let (handle, _) = start(&device);
            deliver(&device, &cpal::Error::new(cpal::ErrorKind::Xrun));
            handle.pause().expect("pause");
            assert_eq!(device.built.lock().unwrap().len(), 1);
            handle.stop();
        }

        #[test]
        fn a_rebuild_that_keeps_failing_is_reported_as_the_failure() {
            let device = Device::default();
            let (handle, _) = start(&device);
            device
                .refuse_rebuilds
                .store(true, std::sync::atomic::Ordering::SeqCst);
            deliver(&device, &rate_changed());

            let deadline = Instant::now() + Duration::from_secs(5);
            while handle.failure().is_none() && Instant::now() < deadline {
                std::thread::sleep(Duration::from_millis(2));
            }
            assert_eq!(
                handle.failure(),
                Some("stream build failed: device is gone".to_string())
            );
            // Only the first build succeeded; every retry was refused, and
            // the worker gave up after the policy's attempts.
            assert_eq!(device.built.lock().unwrap().len(), 1);
            assert_eq!(
                device.attempts.load(std::sync::atomic::Ordering::SeqCst),
                1 + FAST.attempts
            );
            handle.stop();
        }
    }
}

/// `astar-rec-echolink-beat`: an `EchoLink` recording carried a regular beat the
/// speaker never played. These drive the real output path — `Mixer`,
/// `OutputBus`, `fill_output` and its resampler — with EchoLink-shaped
/// arrivals and run the heard tap through the recorder's own 20 ms aligner,
/// all on one simulated clock.
#[cfg(test)]
mod heard_tap_timing {
    use super::*;
    use crate::mixer::{Mixer, RxFrame};
    use crate::router::OutputBus;
    use astar_record::align::Aligner;
    use astar_record::tap::{PcmChunk, tap_channel};
    use std::sync::mpsc::Receiver;
    use std::sync::{Arc, Mutex};

    const BUS_RATE: u32 = 16_000;
    /// Samples per 20 ms GSM frame once the session's 8 kHz is bridged up.
    const FRAME: usize = 320;
    /// Four GSM frames per `EchoLink` packet: 80 ms.
    const PACKET_MS: f64 = 80.0;
    const PACKETS: usize = 75; // 6 s of talk
    /// The output path settles inside this; gaps are only judged after it.
    const SETTLE_MS: f64 = 500.0;
    /// The speaker's first callback comes this long after the first packet
    /// lands: the only cushion a bare lane ever gets.
    const START_MS: f64 = 20.0;
    /// The last packet's audio has played out by here.
    #[allow(clippy::cast_precision_loss)]
    const TALK_END_MS: f64 = PACKET_MS * PACKETS as f64;

    /// The bus output the device was fed: every `read`'s first `n` samples,
    /// which is all `fill_output` ever passes on to the resampler.
    struct Probe {
        bus: OutputBus,
        fed: Vec<f32>,
        dry_reads_after_settle: usize,
        now_ms: f64,
    }

    impl OutputSource for Probe {
        fn read(&mut self, out: &mut [f32]) -> usize {
            let n = self.bus.read(out);
            self.fed.extend_from_slice(&out[..n]);
            if n == 0 && self.now_ms > SETTLE_MS && self.now_ms < TALK_END_MS {
                self.dry_reads_after_settle += 1;
            }
            n
        }

        fn played_silence(&mut self, samples: usize, rate: u32) {
            self.bus.played_silence(samples, rate);
        }
    }

    /// The i16 the heard tap writes for one sent sample (the bus turns i16
    /// into f32 / 32768 and the tap quantises with * 32767, truncating).
    #[allow(clippy::cast_possible_truncation)]
    fn tapped(v: i16) -> i16 {
        ((f32::from(v) / 32768.0).clamp(-1.0, 1.0) * 32767.0) as i16
    }

    /// Distinct, never-zero sample values, so a gap shows as zeros and a
    /// repeat or a loss shows as a break in the sequence.
    #[allow(clippy::cast_possible_truncation, clippy::cast_possible_wrap)]
    fn voice(k: usize) -> i16 {
        1_000 + (k % 20_000) as i16
    }

    /// Arrival times: packet `i` is due at `80 i` ms. The first one is the
    /// slowest through the network and every later one lands up to
    /// `jitter_ms` early (with 30 ms, some back to back), so a bare lane never
    /// genuinely runs dry and every gap in the recording is one the speaker
    /// did not play.
    fn arrivals(jitter_ms: f64) -> Vec<f64> {
        let mut seed: u32 = 0x2026_1101;
        let mut early = || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            f64::from(seed >> 8) / f64::from(1u32 << 24) * jitter_ms
        };
        #[allow(clippy::cast_precision_loss)]
        (0..PACKETS)
            .map(|i| {
                if i == 0 {
                    0.0
                } else {
                    i as f64 * PACKET_MS - early()
                }
            })
            .collect()
    }

    struct Outcome {
        /// The recording's receive lane, one aligner frame per 20 ms tick.
        recorded: Vec<i16>,
        /// What the bus fed the device, quantised as the tap quantises.
        fed: Vec<i16>,
        /// What the heard tap delivered, before the aligner.
        heard: Vec<i16>,
        dry_reads_after_settle: usize,
        aligner_dropped: u64,
    }

    #[allow(clippy::cast_possible_truncation)]
    fn run(device_rate: u32, callback_frames: usize, jitter_ms: f64) -> Outcome {
        let mixer = Arc::new(Mutex::new(Mixer::new()));
        let (to_bus, from_session) = std::sync::mpsc::channel::<RxFrame>();
        mixer.lock().unwrap().add_call(from_session);
        let bus = OutputBus::new(Arc::clone(&mixer), BUS_RATE);
        let (tap, heard_rx): (_, Receiver<PcmChunk>) = tap_channel(1 << 16);
        bus.record_tap().set(Some(tap));
        let mut probe = Probe {
            bus,
            fed: Vec::new(),
            dry_reads_after_settle: 0,
            now_ms: 0.0,
        };
        let mut resampler = (device_rate != BUS_RATE)
            .then(|| AntiAliasResampler::new(BUS_RATE, device_rate).expect("resampler"));
        let (mut src_buf, mut up_buf) = (Vec::new(), Vec::new());
        let mut residual = std::collections::VecDeque::new();
        let mut aligner = Aligner::new(FRAME);
        let mut recorded = Vec::new();
        let mut heard = Vec::new();

        let arrivals = arrivals(jitter_ms);
        let callback_ms = callback_frames as f64 * 1000.0 / f64::from(device_rate);
        let (mut next_packet, mut next_callback, mut next_tick) =
            (0usize, START_MS, START_MS + 20.0);
        let mut sample = 0usize;
        let end_ms = PACKET_MS * PACKETS as f64 + 1_000.0;
        loop {
            // The earliest of the three event streams goes next.
            let packet_at = arrivals.get(next_packet).copied().unwrap_or(f64::INFINITY);
            let t = packet_at.min(next_callback).min(next_tick);
            if t > end_ms {
                break;
            }
            if t == packet_at {
                for _ in 0..4 {
                    let pcm: Vec<i16> = (0..FRAME)
                        .map(|_| {
                            sample += 1;
                            voice(sample)
                        })
                        .collect();
                    to_bus.send(RxFrame::from(pcm)).unwrap();
                }
                next_packet += 1;
            } else if t == next_callback {
                probe.now_ms = t;
                let mut out = vec![0.0_f32; callback_frames * 2];
                fill_output(
                    &mut out,
                    2,
                    1,
                    device_rate,
                    BUS_RATE,
                    resampler.as_mut(),
                    &mut src_buf,
                    &mut up_buf,
                    &mut residual,
                    &mut probe,
                );
                next_callback += callback_ms;
            } else {
                // The recorder's 20 ms tick: drain the tap, take one frame.
                for chunk in heard_rx.try_iter() {
                    assert_eq!(chunk.rate, BUS_RATE);
                    heard.extend_from_slice(&chunk.samples);
                    aligner.push_rx(&chunk.samples);
                }
                recorded.extend(aligner.tick().0);
                next_tick += 20.0;
            }
        }
        Outcome {
            recorded,
            fed: probe
                .fed
                .iter()
                .map(|&s| (s.clamp(-1.0, 1.0) * 32767.0) as i16)
                .collect(),
            heard,
            dry_reads_after_settle: probe.dry_reads_after_settle,
            aligner_dropped: aligner.dropped(),
        }
    }

    /// Zero runs of at least 1 ms strictly between the first and last voice
    /// sample, as (start, length).
    fn gaps(samples: &[i16]) -> Vec<(usize, usize)> {
        let Some(first) = samples.iter().position(|&s| s != 0) else {
            return Vec::new();
        };
        let last = samples.iter().rposition(|&s| s != 0).unwrap();
        let mut out = Vec::new();
        let mut i = first;
        while i <= last {
            if samples[i] == 0 {
                let start = i;
                while samples[i] == 0 {
                    i += 1;
                }
                if i - start >= 16 {
                    out.push((start, i - start));
                }
            } else {
                i += 1;
            }
        }
        out
    }

    fn check(device_rate: u32, callback_frames: usize, jitter_ms: f64) {
        let o = run(device_rate, callback_frames, jitter_ms);
        let what = format!(
            "{device_rate} Hz device, {callback_frames}-frame callbacks, {jitter_ms} ms jitter"
        );
        assert_eq!(
            o.dry_reads_after_settle, 0,
            "{what}: precondition — the speaker never ran dry after settling"
        );
        let expected: Vec<i16> = (1..=PACKETS * 4 * FRAME)
            .map(|k| tapped(voice(k)))
            .collect();
        assert_eq!(
            o.fed.len(),
            expected.len(),
            "{what}: the device got every sample"
        );
        assert_eq!(o.fed, expected, "{what}: the device got them in order");

        // The tap carries what the device was fed: no more, no less.
        assert_eq!(
            o.heard.len(),
            o.fed.len(),
            "{what}: the heard tap delivered {} samples for {} played ({:.0} ms extra)",
            o.heard.len(),
            o.fed.len(),
            (o.heard.len() as f64 - o.fed.len() as f64) / 16.0
        );
        assert_eq!(o.heard, o.fed, "{what}: the heard tap is the played audio");

        // And the recording: no gap after settling, no loss, no repeat.
        let settle = (SETTLE_MS as usize) * 16;
        let late_gaps: Vec<_> = gaps(&o.recorded)
            .into_iter()
            .filter(|&(at, _)| at > settle)
            .collect();
        assert!(
            late_gaps.is_empty(),
            "{what}: {} gaps the speaker never played, first {:?}",
            late_gaps.len(),
            &late_gaps[..late_gaps.len().min(6)]
        );
        assert_eq!(
            o.aligner_dropped, 0,
            "{what}: the recorder threw audio away"
        );
        let voiced: Vec<i16> = o.recorded.iter().copied().filter(|&s| s != 0).collect();
        assert_eq!(voiced, expected, "{what}: recorded audio lost or repeated");
    }

    /// Rob's case: a 48 kHz device with the usual 512-frame callback, the
    /// bus at 16 kHz. Before the fix the tap carried each read's unplayed
    /// headroom as silence: 1280 samples of voice, 84 zeros, 1280 of voice,
    /// 511 zeros — exactly the pattern in the recording that had the beat.
    #[test]
    fn an_echolink_call_records_without_gaps_or_repeats_at_48k() {
        check(48_000, 512, 0.0);
        check(48_000, 512, 30.0);
    }

    #[test]
    fn an_echolink_call_records_without_gaps_or_repeats_at_other_device_shapes() {
        for jitter_ms in [0.0, 30.0] {
            check(48_000, 480, jitter_ms);
            check(44_100, 512, jitter_ms);
            check(BUS_RATE, 320, jitter_ms);
        }
    }
}

/// The receive spectrum gets the sound at the speed the device plays it: the
/// real samples of every read, and silence only where `fill_output` pads. The
/// real `Mixer`, `OutputBus`, `fill_output` and resampler, on a made-up clock.
#[cfg(test)]
mod rx_spectrum_speed {
    use super::*;
    use crate::mixer::{Mixer, RxFrame};
    use crate::router::OutputBus;
    use crate::spectrum::{SPECTRUM_BINS, SPECTRUM_FLOOR_DBFS, SpectrumAnalyzer};
    use std::collections::VecDeque;
    use std::sync::mpsc::Sender;
    use std::sync::{Arc, Mutex};

    const TONE_HZ: f64 = 1_000.0;
    /// Start-up, before anything is judged.
    const SETTLE_S: f64 = 1.0;

    #[derive(Clone, Copy, Debug, PartialEq)]
    enum Feed {
        /// All the sound is waiting before the first callback.
        Flowing,
        /// A 20 ms piece every 20 ms.
        Trickling,
        /// As above, with 300 ms missing out of every second.
        Broken,
        /// No call on the bus.
        NoCall,
    }

    /// One speaker and what plays on it.
    struct Speaker {
        bus: OutputBus,
        device_rate: u32,
        bus_rate: u32,
        callback_frames: usize,
        resampler: Option<AntiAliasResampler>,
        src_buf: Vec<f32>,
        up_buf: Vec<f32>,
        residual: VecDeque<f32>,
        spectrum: Arc<Mutex<SpectrumAnalyzer>>,
        to_bus: Option<Sender<RxFrame>>,
        feed: Feed,
        pieces: usize,
        callbacks: usize,
    }

    impl Speaker {
        fn new(device_rate: u32, bus_rate: u32, callback_frames: usize, feed: Feed) -> Self {
            let mixer = Arc::new(Mutex::new(Mixer::new()));
            let to_bus = (feed != Feed::NoCall).then(|| {
                let (tx, rx) = std::sync::mpsc::channel::<RxFrame>();
                mixer.lock().unwrap().add_call(rx);
                tx
            });
            let bus = OutputBus::new(mixer, bus_rate);
            Self {
                spectrum: bus.rx_spectrum(),
                bus,
                device_rate,
                bus_rate,
                callback_frames,
                resampler: (device_rate != bus_rate)
                    .then(|| AntiAliasResampler::new(bus_rate, device_rate).expect("resampler")),
                src_buf: Vec::new(),
                up_buf: Vec::new(),
                residual: VecDeque::new(),
                to_bus,
                feed,
                pieces: 0,
                callbacks: 0,
            }
        }

        fn time(&self) -> f64 {
            (self.callbacks * self.callback_frames) as f64 / f64::from(self.device_rate)
        }

        /// Send piece `self.pieces` of the tone, unless it is one that is lost.
        fn send_piece(&mut self) {
            let len = self.bus_rate as usize / 50;
            let k = self.pieces;
            self.pieces += 1;
            if self.feed == Feed::Broken && k % 50 >= 35 {
                return;
            }
            if let Some(tx) = &self.to_bus {
                tx.send(RxFrame::from(tone(self.bus_rate, k * len, len)))
                    .unwrap();
            }
        }

        /// Play until `until` seconds have gone by.
        fn play(&mut self, until: f64) {
            if self.feed == Feed::Flowing {
                while (self.pieces as f64) < (until + 1.0) * 50.0 {
                    self.send_piece();
                }
            }
            while self.time() < until {
                while self.pieces as f64 * 0.02 <= self.time() && self.feed != Feed::Flowing {
                    self.send_piece();
                }
                let mut out = vec![0.0_f32; self.callback_frames * 2];
                fill_output(
                    &mut out,
                    2,
                    1,
                    self.device_rate,
                    self.bus_rate,
                    self.resampler.as_mut(),
                    &mut self.src_buf,
                    &mut self.up_buf,
                    &mut self.residual,
                    &mut self.bus,
                );
                self.callbacks += 1;
            }
        }

        fn ffts(&self) -> u64 {
            self.spectrum.lock().unwrap().fft_count()
        }

        fn bins(&self) -> [f32; SPECTRUM_BINS] {
            let mut bins = [0.0; SPECTRUM_BINS];
            self.spectrum.lock().unwrap().copy_into(&mut bins);
            bins
        }
    }

    fn tone(rate: u32, from: usize, len: usize) -> Vec<i16> {
        (from..from + len)
            .map(|i| {
                let turn = std::f64::consts::TAU * TONE_HZ * i as f64 / f64::from(rate);
                (0.5 * 32_767.0 * turn.sin()) as i16
            })
            .collect()
    }

    fn loudest(bins: &[f32]) -> (usize, f32) {
        bins.iter()
            .copied()
            .enumerate()
            .max_by(|a, b| a.1.total_cmp(&b.1))
            .unwrap()
    }

    /// FFTs a second over ten seconds, and what it should be.
    fn measure(device_rate: u32, bus_rate: u32, callback_frames: usize, feed: Feed) -> (f64, f64) {
        let mut speaker = Speaker::new(device_rate, bus_rate, callback_frames, feed);
        speaker.play(SETTLE_S);
        let (from, start) = (speaker.ffts(), speaker.time());
        speaker.play(SETTLE_S + 10.0);
        let rate = (speaker.ffts() - from) as f64 / (speaker.time() - start);
        let promised = f64::from(speaker.spectrum.lock().unwrap().fft_rate_hz());
        (rate, promised)
    }

    fn check(rates: [(u32, u32); 2]) {
        let mut wrong = Vec::new();
        for (device_rate, bus_rate) in rates {
            for feed in [Feed::Flowing, Feed::Trickling, Feed::Broken, Feed::NoCall] {
                let (rate, promised) = measure(device_rate, bus_rate, 512, feed);
                let line = format!(
                    "{device_rate} Hz device, {bus_rate} Hz bus, {feed:?}: \
                     {rate:.1} FFTs/s, promised {promised}"
                );
                println!("{line}");
                if (rate / promised - 1.0).abs() > 0.02 {
                    wrong.push(line);
                }
            }
        }
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }

    #[test]
    fn as_many_ffts_a_second_as_promised_on_a_48k_device() {
        check([(48_000, 16_000), (48_000, 8_000)]);
    }

    #[test]
    fn as_many_ffts_a_second_as_promised_on_a_44k1_device() {
        check([(44_100, 16_000), (44_100, 8_000)]);
    }

    #[test]
    fn as_many_ffts_a_second_as_promised_without_a_resampler() {
        check([(16_000, 16_000), (8_000, 8_000)]);
    }

    /// Sound that trickles in looks like the same sound without the speaker:
    /// one clean peak, and no splatter from silence between the pieces.
    #[test]
    fn a_tone_through_the_speaker_is_as_clean_as_the_tone_itself() {
        for (device_rate, bus_rate) in [(48_000, 16_000), (48_000, 8_000), (44_100, 16_000)] {
            let what = format!("{device_rate} Hz device, {bus_rate} Hz bus");
            let mut speaker = Speaker::new(device_rate, bus_rate, 512, Feed::Trickling);
            speaker.play(3.0);
            let played = speaker.bins();

            let mut direct = SpectrumAnalyzer::new(bus_rate);
            let sound: Vec<f32> = tone(bus_rate, 0, bus_rate as usize * 3)
                .iter()
                .map(|&s| f32::from(s) / 32_768.0)
                .collect();
            direct.push(&sound);
            let mut alone = [0.0; SPECTRUM_BINS];
            direct.copy_into(&mut alone);

            let (at, level) = loudest(&played);
            let (expected_at, expected) = loudest(&alone);
            assert_eq!(at, expected_at, "{what}");
            assert!(
                (level - expected).abs() < 0.1,
                "{what}: {level}, not {expected}"
            );
            for (i, (&p, &a)) in played.iter().zip(&alone).enumerate() {
                assert!(
                    p < a.max(-85.0) + 1.0,
                    "{what}: bin {i} is at {p:.1} dBFS, {a:.1} in the tone itself"
                );
            }
        }
    }

    /// The trace falls when receiving stops, at the speed that was set, and
    /// all the way down.
    #[test]
    fn the_spectrum_falls_at_the_set_speed_when_receiving_stops() {
        for (device_rate, bus_rate) in [(48_000, 16_000), (44_100, 8_000), (16_000, 16_000)] {
            let what = format!("{device_rate} Hz device, {bus_rate} Hz bus");
            let mut speaker = Speaker::new(device_rate, bus_rate, 512, Feed::Trickling);
            speaker.spectrum.lock().unwrap().set_decay_db_per_sec(20.0);
            speaker.play(1.0);
            assert!(loudest(&speaker.bins()).1 > -20.0, "{what}");
            speaker.feed = Feed::NoCall;
            speaker.to_bus = None;
            // The last of the sound is out of the FFT's window by then.
            speaker.play(1.35);
            let (before, start) = (loudest(&speaker.bins()).1, speaker.time());
            speaker.play(2.35);
            let (after, end) = (loudest(&speaker.bins()).1, speaker.time());
            let speed = f64::from(before - after) / (end - start);
            println!("{what}: falls {speed:.1} dB/s, set to 20");
            assert!((speed - 20.0).abs() < 1.5, "{what}: {speed:.1} dB/s");
            speaker.play(7.5);
            assert!(loudest(&speaker.bins()).1 <= SPECTRUM_FLOOR_DBFS, "{what}");
        }
    }
}
