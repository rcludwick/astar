# The RX jitter buffer

Received audio on an AllStarLink call used to stutter on an idle machine, and
disconnecting and reconnecting cured it. The reason was not subtle: **there was
no jitter buffer on the receive path at all.**

`crates/astar-iax/src/runtime.rs` decoded each `VoiceReceived` and pushed the
PCM straight into the mixer lane's residual; `listener.rs` did the same for
inbound legs. The lane's target depth was therefore zero, so any inter-arrival
gap longer than one device callback (~10 ms) was an audible hole, and nothing
at all compensated sender-vs-device clock drift. Nothing counted the holes
either: the mic side had `tx_capture_overruns`, the speaker side had no
underrun counter and no jitter statistics, so "it's stuttering" could not be
turned into a number.

`crates/astar-codec/src/jitter.rs` — a faithful port of Steve Kann's
`jitterbuf.c`, the one Asterisk uses — had been sitting in the tree, complete
with parity tests, used by nothing.

## Why the mixer lane

The buffer lives in `crates/astar-audio/src/mixer.rs`, one per lane, pulled by
the playback clock on every `Mixer::read`.

A jitter buffer has to be **pulled by the consumer's clock**, not pushed by the
producer's. The device callback is the only clock in the system that matters:
it is what decides when a sample is played and it is what runs dry. Putting the
buffer anywhere upstream — in the run loop, on the decode edge — would mean
inventing a second clock to drive it, and then reconciling the two. The mixer
lane is also exactly where the per-call cushion (`residual`) already lived, so
the buffer replaces a mechanism rather than layering on one.

Three consequences fall out of that placement:

* **It is per lane, so it is per call.** Two calls summed onto one bus each ride
  out their own network.
* **Only lanes with a sender clock are buffered.** `RxFrame` carries an optional
  `RxClock { ts_ms, ms }`. Bare PCM — `RxFrame::from(pcm)` — goes straight into
  the residual exactly as it always did: the parrot, announcements, and the
  M17/D-Star/DMR/YSF/NXDN decoders, all of which produce decoded frames on the
  protocol's own tick and have no wire clock to schedule against.
* **The lane paces itself against `JitterBuf::next()`.** `get` hands frames back
  as fast as it is asked, so without the pacing check the first callback of a
  talk spurt would drain the whole cushion it had just built.

## Putting the sender's clock back together

The buffer schedules against the SENDER's timestamp, so the frame has to carry
one. RFC 5456 §6.4 gives a full voice frame the whole 32-bit millisecond
timestamp but a mini frame only its low 16 bits, and the session FSM reports
both as a plain `u32`. `crates/astar-iax/src/rx_clock.rs` anchors on the highest
timestamp seen and restores the high half; without it the clock would appear to
fall off a cliff every 65.536 seconds and the buffer would resynchronise,
audibly. The anchor never walks backwards, so one reordered frame cannot drag
the epoch with it.

The lane then normalises both axes to its own first frame — first timestamp and
first arrival both become zero — so `now - ts` is the transit delay relative to
that frame whatever the two clocks' absolute origins are, and joining a stream
mid-flight costs nothing.

## The Asterisk numbers

`IAX_JITTER_CONFIG` is Asterisk `chan_iax2`'s shipped default, and that is the
point: the node at the other end of an AllStarLink call **is** Asterisk, so
matching its buffer is what makes our playout behave the way operators already
expect.

| | ms | `jitterbuf.c` | meaning |
|---|---|---|---|
| `target_extra` | 40 | slack over measured jitter | the floor the adaptive target sits on |
| `max_jitterbuf` | 200 | ceiling | the depth may not grow past this |
| `resync_threshold` | 1000 | | a delay jump this big, three in a row, rebases the timestamp axis |
| `max_contig_interp` | 10 | ×20 ms | 200 ms of consecutive interpolation ends the talk spurt |

The first two are the knobs: `RxJitterConfig { enabled, min_ms, max_ms }` maps
onto `target_extra` and `max_jitterbuf`. Both bounds are clamped to 0..=500 ms
and a `max_ms` below `min_ms` is raised to meet it — an operator's setting is
repaired, never refused. The resync threshold and the interpolation cap are not
knobs: they are what makes the port behave like the thing it is a port of.

The configuration is live. Switching the buffer **off** mid-call drains what it
is holding into the residual (the audio is received and not yet played, so it
comes out once, in order) and puts the lane on the same direct path bare PCM
takes. Switching it back **on** starts a fresh, empty buffer.

## What a missing frame costs

One interpolation: exactly 20 ms of silence, and no more. There is no
packet-loss concealment. Synthesising a plausible waveform would be a
fabrication about what was received, and on a ham radio link the difference
between "we received this" and "we invented this" is not a detail.

## The counters

| | means |
|---|---|
| `rx_underruns` | Device callbacks that got **no audio at all** while a lane was out of audio mid-talk-spurt. The receive-side counterpart of `tx_capture_overruns`. This is the number that grows while received audio stutters. |
| `rx_jitter_ms` | Measured network jitter: max-min over the delay history, Asterisk's percentile estimate. |
| `rx_jb_depth_ms` | How much audio the buffer is currently holding back. Latency you are paying. |
| `rx_frames_lost` | `jitterbuf.c`'s own `frames_lost`: frames the buffer expected and did not play. Usually an interpolation over a frame that never arrived — but it also counts one the buffer *chose* to skip to shrink an over-deep cushion, and a late arrival gives one back. Read it as "frames that did not reach the speaker", not as a packet-loss count. |
| `rx_frames_late` | Frames that arrived after their play time and were thrown away. |
| `rx_frames_ooo` | Frames that arrived out of timestamp order (reordered in place, not lost). |

`rx_underruns` is deliberately narrow. A lane that is **holding frames back to
deepen its cushion** is doing its job, not starving, so it does not count — the
condition is an empty buffer while the spurt is still open.

With the buffer switched **off** the counter keeps working (a lane counts as
mid-spurt for 200 ms after a timestamped frame, the same window the enabled
path uses) but it does not mean the same thing, and the two numbers must not be
compared. With no cushion there is nothing to run out of: *any* callback that
falls between two arrivals comes back dry and counts one, so what the number
measures off is the phase between the device's callbacks and the network's
20 ms frames. It is a liveness check on the wiring, not a control reading. The
counter is only meaningful with the buffer on.

A clean end-of-transmission does **not** produce underruns: the buffer covers
the first ten missing slots with interpolations — which is what `rx_frames_lost`
is for — and then declares the spurt over. Underruns mean something went wrong,
which is what a health counter is supposed to mean.

## The conference bridge has its own, smaller cushion (iax-confjb)

astar-server's conference bridge does not play to a device. It mixes once
every 20 ms tick on its own thread, and sends each member the sum of the
others. Until 2026-11-14 it read each member's input with nothing held back,
so a frame that arrived a few milliseconds after its tick edge missed it: the
mix sent the other members silence for that tick and two frames' worth on the
next, a 20 ms stall followed by a 40 ms repeat or gap. nodebench measured it
in about half the overs of `speech_server_to_node` (RIG.md, Speech echo, S3
and S6).

The bridge does not reuse `jitterbuf.c`, for three reasons:

* **Its clock is the tick, not a device callback.** It drains members once
  per 20 ms, so the arrival times it could feed `put` are quantised to a
  tick. The adaptive estimate would read 0 or 20 ms of jitter and nothing in
  between.
* **It shrinks by dropping voice.** `jitterbuf.c` throws a frame away to pull
  an over-deep buffer back to its target. On a speaker that is a click; in a
  bridge it is a 20 ms hole in what every other member hears, which is the
  defect being fixed.
* **The tail.** It interpolates up to ten frames (200 ms) before it calls a
  spurt over, and the bridge's "is this member talking" decides who is sent
  the mix.

So `crates/astar-audio/src/dejitter.rs` is a fixed-depth queue keyed by the
sender's timestamp. The first frame of a spurt is held two ticks (40 ms, the
same slack `IAX_JITTER_CONFIG.target_extra` gives the receive side) and each
later frame plays at the tick its timestamp puts it on, so a frame up to
40 ms later than the spurt's first one still makes its tick, and the delay it
adds is 40–60 ms. A frame that misses its tick anyway is a tick of silence;
when it then arrives with nothing queued behind it, the schedule slips back
as many ticks as the frame is late, so it and everything behind it play, and
the hold deepens by as much, to at most ten ticks (200 ms, the receive side's
`max_jitterbuf`). A spurt with no late frame halves how far the hold sits
above the base. A lost frame is one tick of silence in its place, never an
invented waveform. Five empty ticks end the spurt, and the next frame anchors
a new one, so delay never carries from one over to the next. The ended
spurt's timeline is kept for a second, though: a frame that is late on it is
the end of a stall, not a new over, and resumes it.

The ceiling was four ticks (80 ms) until nodebench Finding 9. A path that
stalls 150–265 ms and then delivers what it held in one burst ended the spurt
after 100 ms, and the burst then started a fresh one whose trim threw away
all but its newest frames: 180–260 ms of a picture lost at each stall, where
a stock node's jitter buffer only delayed it. Now a stall costs one silence
the length of the stall, the hold grows to cover it, and the next stall of
that size costs nothing. Only frames with a sender clock go through it; bare PCM
(the local mic, M17, EchoLink, Discord) is read as before. The parrot reads
its caller without it: it records what the caller sent, and has no listener
whose timing a cushion would protect.

Two things outside the queue had to change with it, both found by the rig:

* **The mixing thread catches up a late tick.** Under host load it woke
  20–40 ms late now and then and then skipped a tick, so the bridge sent 49
  frames that second and every member fell a frame further behind, which the
  cushion then trimmed as a gap. A late tick is now followed by one that runs
  at once; only a stall over 100 ms gives up the ticks it missed.
* **Link keying waits for the audio.** `Manager::sync_link_keying` keys the
  node links while a member's peer is keyed. A peer's `RADIO_UNKEY` follows
  its last voice frame at once, and the cushion was still holding that
  frame, so the link unkeyed and closed its TX on the over's last 40–60 ms.
  A member that was keyed now counts as talking while the bridge still holds
  audio of its over (`Conference::member_holds_audio`), for at most
  `KEY_TAIL` (320 ms: the cushion's 260 ms worst-case drain plus one 50 ms
  pump) after a pump last saw it keyed. The tail only extends a key that was
  really there. A source whose voice passes without `RADIO_KEY` (a plain
  IAX2 client, or an `app_rpt` node in NEWKEY mode, which keys by voice and
  sends `RADIO_UNKEY` but never `RADIO_KEY`) keys nothing, as before.
