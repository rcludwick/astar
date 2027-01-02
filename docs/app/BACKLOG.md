# Backlog

Durable backlog for **astar**.

Session work goes in the **Claude Code task tracker** (`TaskCreate` / `TaskUpdate` /
`TaskList`): create a task before starting, mark it `in_progress` when you pick it up,
`completed` when it's done. Anything that outlives the session belongs in this file.

Migrated off the **beads** (`bd`) tracker on 2026-07-29 — do NOT invoke `bd`.
The 32 open items below each carry their full description and design text
inline. All 129 issues (107 of them closed) were exported to
`docs/issues-archive.jsonl`, which is gitignored and local-only; a committed copy of the
tracker's final state survives in git history at the migration commit.

## Open items (83)

### astar-acctcall — saving or clearing the AllStarLink account hangs up a live call
*P2 medium · bug · labels: macos, settings, cx:2*

Found 2026-12-08 in review of the Settings Test buttons. The engine takes the AllStarLink account when it is built, so `CredentialsView` builds a new station after every autosave and after Clear, and hands it to `CallSession.reconfigure`. Nothing there asks whether a call is up. The old station is released, and its `deinit` disconnects whatever it had, on any network. Correcting your callsign or password during a net is enough to drop you from it. The Test buttons no longer do this: they refuse while a call is up and the account still has to be saved. The autosave waiting at that moment still runs, though, so pressing Test within 0.7 seconds of typing is refused and the call drops anyway.

Save to the Keychain at once, but put off the rebuild until the call ends, and say so under the password ("Saved. Used after this call."). `CallSession.hasCallOrDial()` answers whether a call or a dial is in the way on any network. Ask it rather than `status`, because the poll loop stops while Settings is open; for the same reason, the end of the call needs a trigger that works with Settings open. Clear should delete the saved account at once and put off only the rebuild.

### astar-vocals-ship — ship the vocals vocoder once its author licenses it
*P3 low · feature · labels: macos, vocoder, licensing, cx:2*

Gregg Wonderly's vocals vocoder works in source builds made with `ASTAR_VOCALS=1` (D-Star and P25 receive, chosen in Settings → Vocoders), but its source has no licence, so nothing that ships may carry it. When Gregg adds a licence astar can take: record it in `LICENSE-EXCEPTIONS.md` as a numbered section, relax `ci/guard-vocals.sh` rule 3 (shipped builds never carry it) and the overlay invariant, decide whether to vendor it as a licence island (the overlay and the committed stub then go away), let `just dmg` accept it, and give astar-server a release set that can include it. Keep AMBE+2 (`hr`) off whatever the licence says: US 8,359,197 runs to 2028-05-20. The Windows/Linux clients owe the same picker through `astar-uiclone`.

### astar-audio-flake — the astar-audio router timing tests flake under a loaded `just ci`
*P3 low · bug · labels: tests, cx:1*

A few astar-audio router timing tests fail now and then when `just ci` runs the whole workspace in parallel, and pass when run alone. Make them independent of wall-clock load (an injected clock or wider margins) so a green `just ci` stops needing a rerun.

### astar-bluetooth-advanced-flake — `testABluetoothButtonsAdvancedOpens` fails now and then in a full `just app-test`
*P3 low · bug · labels: macos, tests, flaky, cx:1*

In `SettingsControlsTests.swift`, the test presses **Advanced** in a config's Bluetooth card and expects "expanded"; three full runs on 2026-12-30, on two branches that don't touch that control, found "collapsed" instead. It passed every time it was run again. The cause isn't proven. One guess to check first: a new config's card asks for the name field's focus through `DispatchQueue.main.async` in its `onAppear` (`SetupsView.swift`), and on a busy Mac that may land after `OffscreenHost.settle()` has stopped waiting, so the press is lost. Find out which, then wait for the thing itself rather than for a time.

### astar-b02hw — Rob's hardware checks for the B02PTT button, before the release that ships it
*P1 high · task · labels: macos, ptt, bluetooth, hardware, test, cx:3*

The Bluetooth PTT work is built and unit-tested, but nothing has yet
watched a real Inrico B02PTT or opened Bluetooth: running the app, the
Bluetooth permission prompt and pressing the button are Rob's alone. Until
these pass, the settle window (300 ms), the RSSI bands (−65 / −80 dBm), the
2.5 s link-loss and 1.5 s hung-app figures are the design's numbers, not
measured ones; if any moves, `MachineConfig::DEFAULT`, its pinned tests and
`docs/site/macos/bluetooth-ptt.md` move with it.

**Listen-only** (`IAX_BLE_TESTS=1 swift Tools/b02ptt-watch.swift`, button on
and nearby; it links nothing from astar and never builds a `Station`):

1. Does the button send its current state on subscribe, and how late? (A held
   state reported after the 300 ms settle window would key without a fresh
   press: the accepted residual risk of the conditional latch.)
2. `readRSSI` round trip, and how often a healthy link misses a 500 ms reply.
3. Does LE advertising stop while HFP is connected, and does
   `retrieveConnectedPeripherals` still find the unit?
4. Press-to-notify timing.
5. RSSI "across the room" and "next room" (sets the bands).

**Keying, only into the local M17 parrot** (`just m17-parrot 17000`, astar's
M17 at `127.0.0.1:17000` module A, never a live node, radio side into a dummy
load or unpowered):

1. Choose the B02PTT in Quick settings, confirm, press, hold, release.
2. Pull the battery mid-press and time the unkey.
3. Walk out of range mid-press.
4. Turn Bluetooth off mid-press.
5. Close the lid mid-press.
6. Space tap during a B02PTT over stops it.
7. VOX on, B02PTT pressed, then talk and stop: the over must not drop.
8. Transmit time-out at 1 min: a held B02PTT stops at 1 min with the banner;
   Space then B02PTT then release Space still stops 1 min after Space keyed;
   continuous VOX stops at 1 min and keys again only after a pause longer
   than the Hang Timeout.
9. Switch between a UCI150 config and a B02PTT config: only one PTT device
   works at a time.
10. The HFP mic opens without a gap when keyed.
11. Sleep the Mac (or Bluetooth off and on) with the button up: "reconnecting…"
    then connected, and the first press keys. Repeat holding the button
    through the drop: "release to arm", and only a release then a fresh press
    keys.
12. **HFP reconnect while held.** With **Use B02PTT-xxxx for mic and
    speaker** on, hold the button while the headset's HFP link drops and comes
    back (walk out of range and back, or toggle the headset in Bluetooth
    settings). The over must end unkeyed, the audio route must recover
    without a restart, and nothing may key until a release and a fresh press.
13. **An over with the astar window closed.** Close the window (menu-bar
    only) and key with the B02PTT: it keys and unkeys as with the window
    open, the poll keeps running while a unit is linked, and a forced stop
    (pull the battery, or let a 1 min time-out fire) still ends unkeyed. With
    no banner in view, note how you learn the over ended (`astar-txnotify`).

Also from the build: serial unplug while keyed; the permission prompt's
timing and text; config import and deletion with a button set up; quit while
keyed; Bluetooth off at launch; relaunch with no ★ default; light and dark,
VoiceOver and Reduce Motion on the picker, setup flow, chip, banner and
time-out slider; setup from each entry point and the audio helper.

### astar-mobileble — Bluetooth PTT buttons on the iPhone and Android clients
*P2 medium · feature · labels: ios, android, ptt, bluetooth, cx:3*

Rob wants the Pryme buttons (PTT-Z, PTT-M600) and the B02PTT to work from
the phone too, for example while biking (2026-11-30). The device table, the
decode rules and the button state machine already live in the engine
(`crates/astar-ble-ptt`), so the mobile clients inherit every row. What each
client owes is its own Bluetooth central, the same reviewed shape as
`apps/macos/Packages/AstarUI/Sources/AstarUI/CoreBluetoothCentral.swift`:

- **iPhone:** CoreBluetooth, as on the Mac. Expand short UUIDs (`FFE0`) to
  the full form before comparing them, as the Mac's `fullUUIDString` does.
  Keeping the button alive while the screen is locked needs the
  `bluetooth-central` background mode.
- **Android:** `BluetoothLeScanner` and `BluetoothGatt`, through the Skip
  bridge. Android reports UUIDs in full, but the engine accepts either form.
- **Both:** nothing writes to the device; the confirm press binds to that
  phone; and the lease, the transmit time-out and release-to-arm all hold,
  because they are the engine's. A paired Pryme is already held by the OS and
  no longer advertises, so the client must also look among connected
  peripherals (the Mac does, through `retrieveConnectedPeripherals`). The
  M600 needs pairing for its extra keys, and its PTT key kept working while
  paired on the Mac (15 min, zero drops). The PTT-Z needs no pairing.

**The PTT-M600's extra keys** (+/−, ←/→). Built on the Mac (2026-11-30):
`RemoteKeysController` reads them once the M600 is paired in System Settings
and astar has Input Monitoring. The measured facts (`Tools/hid-button-probe.swift`):

- The M600 uses one Bluetooth LE link for everything. The PTT key is the
  `01`/`00` notification on `FFE1`, paired or not.
- The extra keys arrive over that same LE link as a BLE HID-over-GATT
  consumer-control remote, which macOS only exposes once the M600 is paired.
  Each is a one-byte report: `40` is + (volume up), `20` is − (volume down),
  `01` is ← and → (the two send the same byte, so astar treats them as one
  key: tap = next starred repeater, 0.6 s hold = previous), `00` is release.
  Holding + or − sends one press; the repeats come from macOS, so astar
  repeats the step itself.
- Paired, the PTT key keeps working: a 15-minute paired run had no drops
  and every PTT press arrived.
- While a phone holds the M600, the Mac may not get it. Power-cycling it
  clears a dropping link.

What each phone client owes: route the same four keys (Android: check
whether the playing app gets them as media keys; iPhone: whatever the HID
or media-session route allows), with the same actions: volume, the starred
repeater cycle with the spoken name, and PTT with no call dialing the
selection without keying. The map and the decisions live in the engine's
`BLERemoteKeysMachine`, so the clients inherit them.

Waits on the mobile stage 1 groundwork (`work/mobile-stage1a`).

### astar-blescan — Bluetooth PTT: bound the background scan, and say when a config's button is unknown
*P3 low · bug · labels: macos, ptt, bluetooth, ui, cx:2*

Two quiet behaviours in `BluetoothPTTController` (AstarCore), both failing
safe (nothing keys), both worth fixing once Rob's hardware checks
(`astar-b02hw`) have tuned the search window.

1. **The background scan never ends.** Outside setup, `seek()` starts an
   unfiltered scan whenever `retrievePeripherals` returns nothing, and
   `finishSearch` stops a scan only during setup or once a unit is linked.
   So when a confirmed button is off or away and CoreBluetooth has forgotten
   its identifier, the scan runs for as long as the config is active. The
   cost is power, not safety. Bound it (a duty cycle, or a scan only on
   wake, Bluetooth on and an explicit Search), and show the chip as
   "not found" rather than searching forever.
2. **An unknown device attaches silently.** If the config's PTT names a
   device this build's table does not list (for example a config imported
   from a newer astar), or `BLEButtonMachine` fails to construct, `attach`
   publishes the spec and returns with no machine, `needsSetup` false and
   status `.disabled`. The chip is hidden and Set up does nothing, so the
   user sees no status and has no way forward. Publish a "this button isn't
   supported by this version of astar" status, with the chip and the PTT
   row saying so, and log it.

The astar-uiclone clients owe the same behaviour.

### astar-hdrstrip — a compact node and TX/RX strip in the header once the meters scroll away
*P2 medium · feature · labels: macos, ui, meters, cx:3*

Asked 2026-10-10 (Rob); design agreed. When the main window is scrolled far enough that the TX/RX meters leave the view, a small strip fades in on the right of the header, beside "astar / AllStarLink client". The trigger is the meters scrolling out of view (Rob's choice), not any scroll at all, so the strip never duplicates meters already on screen. It fades out when the meters come back or the call ends. It is an inset in the header, not a separate window.

- **Content:** the connected node, as `connectedTargetLabel(for:)` gives it (the reflector and module on M17), plus a thin red TX bar and a thin green RX bar, each with a small TX/RX label and no percentages. At the 310 pt minimum width the node shortens to its number; the bars stay.
- **Performance:** a leaf view that observes `CallMeters` directly, like `VUMetersPane`, so the ~20 Hz ticks re-render only the strip (astar-3e04).
- **Scroll detection:** the deployment target is macOS 14, so not `onScrollGeometryChange` (macOS 15). Report the meters' frame through a preference key in the ScrollView's named coordinate space. The strip shows when the meters' maxY is at or above the viewport's top edge and a call is up.
- **Accessibility:** light and dark mode, and Reduce Motion drops the fade. VoiceOver reads it as one element, "Call summary: node 12345, TX 40 percent, RX 62 percent", and skips it while it is hidden.
- **Tests:** the show/hide rule and the node label are pure AstarCore functions with exact-value tests (in a call with meters hidden → shown; meters visible, or no call → hidden; the compact label at narrow width). Check light and dark screenshots. Update the main-window docs page and the `docs/FEATURES.md` row, with Windows/Linux "paused".

### astar-livedev — switching config mid-call saves the new devices but leaves the call on the old ones
*P1 high · bug · labels: macos, audio, configs, cx:5*

Found 2026-10-10 testing the B02PTT. astar launched on the starred default (UCI150) and was connected to the M17 parrot. Then the B02PTT config was selected. The menu showed the B02PTT as mic and speaker and saved both. But `Station::set_devices` only records what the *next* connect will open (`station.rs:535`), so the live call kept capturing and playing through the UCI150's sound card. Nothing on screen said so. Every test over went through the wrong mic, and the playback came out of the wrong speaker. It looked like a bad Bluetooth mic until CoreAudio's running-device list showed "USB Audio Device" running and the B02PTT idle.

Fix: picking a config, or a mic or speaker in Quick settings, during a call moves the live call to the new devices. The engine re-opens the mic lane and the output bus on the new devices without dropping the call (rebind the lane the way `set_gate`'s callers rebind a destination). Any PTT hold or transmit time-out survives the switch. If a live rebind fails, the call stays on the old devices and the menu says so in plain words, such as "Still using USB Audio Device until you reconnect." It must never show devices the call is not using.

Tests: a fake backend that records opens. A config switch mid-call opens the new input and output once and closes the old ones, and the snapshot reports the devices actually open. A failed open keeps the old devices and surfaces the message. The FEATURES row for configs and the configs docs page say what happens mid-call.

### astar-txeq — a per-config TX equaliser, with a B02PTT preset for its missing mids
*P1 high · feature · labels: audio, macos, engine, bluetooth, cx:5*

Measured 2026-10-10 on the Inrico B02PTT's mic, the same voice through two mics, each band relative to 300–500 Hz. The B02PTT has a strong hump at 300–500 Hz, then falls 9 dB at 500–800 Hz and 19 dB at 800–1250 Hz. That is 4–6 dB further down than the UCI150's hand mic through the middle of the voice, while 2–3 kHz sits about 8 dB brighter. Rob heard the same: mids down by at least 10 dB, a boxy, hollow voice. The measurement is roughly ±3 dB (different sentences; the UCI150 recording went through Codec 2), but the drop is clearly real.

astar's mic chain has no EQ stage: input gain, then the noise gate or RNNoise, the compressor and TX trim (`MicLane::dsp_quantize`, `crates/astar-audio/src/router.rs`). A mic profile only notches out hum.

- **Engine:** an EQ stage in the mic lane after input gain and before noise reduction, so the denoiser and compressor see the corrected voice. A few biquads (low shelf, two or three peaking bands, high shelf) at the pipeline rate. Parameters are set live from the control side the way the compressor's level is: an atomic generation and a rebuild on the audio thread with no allocation. Off means byte-identical output. It goes through the C ABI (`just cbindgen`), the Swift binding and the Python binding parity.
- **Config:** an additive `Setup` field (no `ConfigVersion` bump) holding the bands; it travels in `.astarconfig` exports. Absent means off.
- **B02PTT preset:** applied when a config picks the B02PTT for its mic ("Use B02PTT-6522 for mic and speaker"). Starting point: about −5 dB peaking at 400 Hz (Q ≈ 1.2) and +8 dB peaking at 1 kHz (Q ≈ 0.9), tuned by ear on the M17 parrot, with the result recorded in the preset. The preset also sets the processing Rob chose by ear on 2026-10-10 (B02PTT on the M17 parrot, with the speaker working): noise reduction on, compression on at level 0.4, input gain 1.0 (unity; the raw mic delivers voice around −25 dBFS RMS, peaks near −9) and TX trim about 0.26. At that trim the voice reached the parrot at −31 to −43 dBFS RMS with peaks −11 to −16, a little low; check it against the TX meter and raise it toward 0.5 if other stations hear it quietly. Today those values live in the global M17 overrides (`m17.audio.*`), which apply to every config. The preset belongs to the config, so the B02PTT's processing must not leak into the UCI150's M17 calls.
- **UI:** under the mic's advanced settings, progressive disclosure: an on/off switch, the preset name, and a small band editor with a live response curve, in light and dark mode, with VoiceOver values for each band. The TX spectrum already in the window shows the effect.
- **Tests:** exact-value biquad tests (the gain at the centre frequency within 0.1 dB, unity far from the band), off is byte-identical, a parameter change takes effect without a glitch, and a mutation check on the bypass. Docs page and `docs/FEATURES.md` row, with Windows/Linux "paused".

### astar-txnotify — macOS notification when transmit is force-stopped
*P3 low · feature · labels: macos, ptt, ui, cx:2*

A forced stop (transmit time-out, Bluetooth button link lost, lease expiry, Bluetooth off, sleep) shows an orange banner in the astar window for 8 s and a VoiceOver announcement. With the window hidden — menu-bar only, or another app in front — nothing tells the operator why the over ended. Post a user notification with the same text when the astar window is not key, and ask for notification permission the first time a forced stop happens, never at launch. Take the text from `BluetoothPTTPresentation` so the banner and the notification cannot disagree. Left out of the first Bluetooth PTT release on purpose (decided 2026-10-08, Rob). The astar-uiclone clients owe the same.

### astar-voxstop — Should the VOX indicator become an on-screen stop?
*P3 low · feature · labels: macos, ptt, ui, accessibility, cx:1*

With VOX on, the call card shows the VOX indicator in place of the PTT button, and the indicator has no click, no VoiceOver action and no hint. So while the Bluetooth button or VOX holds the key, the only stops are Space (with the astar window in front) and turning on TX disabled — listening only. The Bluetooth PTT work kept the indicator unchanged on purpose (its design froze it). Question for Rob: should it become a click and VoiceOver stop while another source holds the key (a stop only, never a key), as the PTT button is with VOX off? If yes, the stop goes through `CallSession.stopAllTransmit()`, and the "With VOX on" sentences in `docs/site/macos/bluetooth-ptt.md`, `docs/site/about/safety.md` and `docs/site/macos/first-run.md` change with it. The astar-uiclone clients owe the same answer.

### astar-dmr-keychain-wipe — a failed Keychain read followed by a save wipes every DMR password
*P2 · bug · labels: app, keychain, dmr, cx:2*

Found during EchoLink Task 16. `KeychainDmrPasswordStore.load()`
(`apps/macos/Packages/AstarCore/Sources/AstarCore/DmrPasswordStore.swift:69`)
returns `[:]` both when there is no item and when the read **failed** (a
locked Keychain, a denied access prompt, a decode error). `save` and
`remove` then write that empty map plus the one change back, so a single
failed read followed by a save loses every other system's saved password.
The EchoLink store already tells the two apart: `KeychainItem.readChecked()`
throws on a failed read, and `KeychainEchoLinkCredentialStore` refuses to
write after one. Do the same here, with a test using a failing
`KeychainBackend` that checks the other systems' passwords survive. The
AllStar store (`KeychainCredentialStore`) writes the whole value at once and
does not read first, so it does not have this bug.

### astar-uiclone — replace the Iced client: one look and feel on Linux, Windows, iOS and Android
*P1 high · epic · labels: gui, cross-platform, ios, android, ui, design*

Decided 2026-10-08 (Rob): **Iced goes.** Its look falls well short of the
macOS app, and "same look and feel on every platform" cannot be met on top of
it. The goal is a complete look-and-feel clone of the macOS SwiftUI app on
Linux, Windows, iOS and Android: same layout, controls, flows, wording and
light/dark theming, with each platform's native conventions where they matter
(menus, file dialogs, notifications, accessibility).

Scope:

* **Pick the replacement toolkit first.** It is a design spike with Rob's
  sign-off, judged against the macOS app side by side, not on paper. It must:
  * bind the Rust engine (`crates/`) without a second copy of any
    protocol, audio or PTT logic, so fat core and thin views still hold;
  * reach all four platforms;
  * meet the accessibility bar.
  iOS may simply be the existing SwiftUI app, since `apps/macos` already
  targets it. If so, the toolkit choice covers Linux, Windows and Android.
  **Decided 2026-11-20 (Rob) for the phones:** iOS is the existing SwiftUI
  app, and Android is the same views through Skip, on the condition that a
  release build keeps up with the live meters on a real phone. The design
  and the spike report are in the notes site
  (`superpowers/designs/astar/2026-11-20-mobile-clients-design.md`,
  `superpowers/notes/astar/2026-11-20-skip-spike-report.md`). Windows and
  Linux are still open: a desktop spike will try the Android screens through
  Compose Multiplatform. The same day Rob raised the Mac app's floor to
  macOS 14 and the iPhone floor to iOS 17, because Skip's Android views can
  only observe `@Observable`. **Stage 1a landed that change** (branch
  `work/mobile-stage1a`, 2026-11-23): the floors are macOS 14.0 and iOS 17.0,
  every app model is `@Observable`, the views follow them without Combine
  (`watch()` in AstarCore replaces the `$published` sinks), the level graph,
  spectrum and banner timer draw without `Canvas` or `TimelineView`, and
  `just app-shots-check` draws every screen offscreen and fails on any picture
  that changed. **Stage 1b landed the AstarUI part** (branch `work/mobile-stage1b`,
  2026-12): the SwiftUI screens live in `apps/macos/Packages/AstarUI` and build
  and run on the iPhone simulator as well as the Mac. Plan 1c (tokens and
  astar's own controls) comes next; the results are in the notes site
  (`superpowers/notes/astar/2026-11-21-mobile-stage1a-results.md`).
  **Measured and decided 2026-11-20:** Skip as built failed the condition on
  a Pixel 11 Pro XL (87 to 91% late frames); a hybrid passed (under 0.2%).
  So on Android the parts that animate continuously (meters, level graph,
  spectrum) are drawn directly in Compose and fed from shared Swift, and
  everything else is the shared SwiftUI. A mid-range phone is still to be
  measured before release.
* **Feature parity is measured against `docs/FEATURES.md`.** Every row the Mac
  has, the new client has, before Iced is removed.
* **Retire `apps/gui`** (crate `astar-gui`) only once the replacement reaches
  parity on Linux and Windows. Remove its `just gui-*` recipes and its CI and
  docs references in the same change.

**EchoLink's pane is owed to the replacement client** (2026-10-28): the
Windows/Linux client is paused, so `apps/gui` has no EchoLink UI and its
`docs/FEATURES.md` cells read "paused". The engine side (login, station list,
call, chat, the GSM codec) is all in `crates/` behind the `iax_station_echolink_*`
C ABI, so the new client needs only the pane: login with the
"Log in automatically" switch and a password in the platform's secret store,
the filtered station list with its free/busy dots, the call view with the
station's information text and the chat. `docs/site/macos/echolink.md` is the
reference for its look and wording.

This supersedes the `gui-rs:` parity items below (astar-guidv, astar-1efc,
astar-651e, astar-a5c8, astar-b2dc, astar-b692, astar-c450, astar-fd98,
astar-6193, astar-99e6, astar-e396) and the gui-rs half of astar-f92a. Each
becomes a parity requirement on the new client rather than Iced work, so close
them against this item when the replacement lands, not before. The Android
audio spike (astar-6a8e) and the iOS audio spike (astar-44c3) are
prerequisites, not duplicates.

### astar-phonesettingslinks — The iPhone's "open Settings" buttons use the Mac's addresses
*P2 medium · bug · labels: ios, cx:1*

Raised 2026-12-27 by the review of the iPhone's large-text work. When the
microphone or Bluetooth is off or refused, astar offers a button that opens
the right page of the system's settings. The addresses behind those buttons
all start with `x-apple.systempreferences:`, which only the Mac knows
(`MicrophoneAccess.swift`, and `settingsLink(for:)` in
`BluetoothPTTSettingsText.swift`, both in AstarCore). On the iPhone the
button probably does nothing. **Not tried**: this comes from reading the code.

On the iPhone, open astar's own page in Settings instead
(`UIApplication.openSettingsURLString`), where the microphone and Bluetooth
switches for astar are. That page cannot turn Bluetooth itself on, so for
"Bluetooth is off" say where the switch is. A test should check that no
address the iPhone offers starts with `x-apple.systempreferences:`.

### astar-pttcancel — Does the Mac's Hold to Talk unkey when the press is cancelled, not released?
*P2 medium · bug · labels: macos, ptt, safety, cx:2*

Raised 2026-11-20 by the reviews of the phone spike builds, where the same
pattern was a real fault: a touch cancelled by the system left the
transmitter keyed with no finger down. **Not verified on the Mac.** Check
first, then fix only what is real.

The Mac's on-screen button (`pttButton`, `AstarUI/Main/MainPanel+CallPane.swift`,
about line 613) keys in a `DragGesture`'s `onChanged` and unkeys in its
`onEnded`. SwiftUI does not call `onEnded` when a gesture is cancelled. So
the unkey depends on nothing else cancelling the press. Cases to try by
hand, mouse button held on Hold to Talk in each:

* the popover or window closes (Escape, or the app is hidden with ⌘H);
* another app comes to the front (⌘Tab);
* Settings opens under the press (⌘, on the Mac, or a second finger on a
  Settings gear on the iPhone): the call pane, and the button with it, leaves
  the screen. Found by reading the code, 2026-12-29;
* the call ends from the far side, so `.disabled(session.status != .answered)`
  flips under the press;
* the Mac sleeps or the screen locks.

For each, note whether the engine unkeys and whether the view's `keyed` flag
clears. A stuck flag alone is the mild form: `setKeyed` returns early when
`keyed` already matches, so the next press does nothing until a release. A
keyed engine with no button held is the serious form, bounded only by the
transmit time-out.

If any case fails: track the press with `@GestureState`, which resets on
cancel, and unkey on `onDisappear`, on the app resigning active, and when
the status leaves answered. The decision "must this unkey?" is a pure
function with exact-value tests; the phone spike wrote one
(`PhoneKeyPolicy`, on the `work/mobile-spike` branch, never merged) that
can be the model. Nothing in the fix may ever key. The `astar-uiclone`
clients owe the same behaviour.

**Fix this before anyone transmits from an iPhone** (2026-12-27). The iPhone app
uses this same button, and there the system does cancel touches, for example
when a call comes in. The button also sits inside the panel's `ScrollView`. When a finger on Hold to Talk drifts far
enough to scroll the panel, iOS can cancel the touch, `onEnded` then never
runs, and the radio could stay keyed until the transmit time-out. Large text
makes this likelier, because the panel is then taller than the screen and
scrolls more. The part about scrolling comes from reading the code. It has not
been tried, on a phone or in the simulator.

`RidgeTurningArea` for the Mac, in `RidgeTurning.swift` (AstarUI), has a
`@GestureState` to copy. It is true while a drag goes on and falls back to false
when the drag is cancelled too, and an `onChange` of it ends the drag.

### astar-car — astar in the car: Apple CarPlay and Android Auto
*P3 low · feature · labels: ios, android, carplay, android-auto, ui, safety, design*

Asked 2026-11-20 (Rob), while the phone clients were being designed. Once
the iPhone and Android apps exist, show astar on the car's screen: Apple
CarPlay for iPhone and Android Auto for Android. It depends on the phone
apps (`astar-uiclone`; the design is in the notes site at
`superpowers/designs/astar/2026-11-20-mobile-clients-design.md`), which
leaves both out of its first stages on purpose.

Needs its own design before any code. What that design has to settle:

* **What each platform allows.** Neither lets an app draw its own screen.
  CarPlay offers fixed templates per app category, and each category needs
  an entitlement Apple grants on request, so the first step is finding
  which category a ham-radio voice client fits (audio, communication, or
  none) and applying. Android Auto has its own categories and review. The
  "same look on every platform" rule cannot hold on a car screen, so the
  design says what stays the same: the wording, the order of things and
  the states.
* **What the car screen shows.** At least: the connected node and whether
  it is receiving, favourites and recents to connect to, and disconnect.
  Nothing that needs reading or typing while driving.
* **Transmit, and it is a safety question.** The standing rule holds: only
  a person starts a transmit, and nothing remote or automatic keys. Decide
  whether the car offers any way to key at all (a steering-wheel button, an
  on-screen hold, the Bluetooth PTT button only), under the same global
  transmit time-out. A voice assistant must never key. Listening only is an
  acceptable first version.
* **Audio.** The car is one more audio route. A phone call, navigation
  prompt or the car taking the audio stops any transmit at once, as on the
  phone.
* **Local law.** Operating a radio while driving is restricted in some
  places. The docs page says so plainly and leaves the choice to the
  operator.

Tests: the car screens are driven by the same fake station as the phone
screens, and no test keys or connects anywhere but `127.0.0.1`. Docs and
`docs/FEATURES.md` rows land with the code, per platform.

### astar-guidv — the Iced client has no digital voice at all
*P2 medium · feature · labels: gui, cross-platform, dstar, ysf, cx:8*

Found 2026-09-05 while landing `Network.ysf` in the Mac app. `apps/gui`'s
`Network` enum stops at `Allstar`/`Hamlink`/`M17`: there is no D-Star, and now
no YSF either. Windows and Linux cannot reach either dongle network.

This is the cross-platform principle unmet — "every feature ships on all
platforms with per-platform native UI" — and it is one job, not two. The
last-heard rows landed on the Iced status card (heard-history Task 7) — that
part is done, though they can only ever populate on M17 today, because the
dial arms this client still lacks are exactly what would put a D-Star, YSF,
NXDN or DMR link up for them to report. What is still missing is the rest of
the digital-voice layer for that client: the availability capability plumbed
from the snapshot, the dial arms for D-Star/YSF/NXDN/DMR, and the YSF
unsupported-mode warning.
`astar-station` is linked directly there, so none of it needs ABI work — §3
of the YSF design is the whole story for this client.

Deliberately NOT half-built with the YSF work: a picker entry that could never
connect is the same mistake as one that always fails to. D-Star should land
first, since YSF was modelled on it and shipping YSF ahead of it on Linux
would be backwards.


### astar-menu — MainMenu.install never wins; SwiftUI's default menu ships instead
*P3 low · bug · labels: macos, ui, cx:2*

`MainMenu.install` (astar-1f7d) replaces `NSApp.mainMenu` in
`applicationDidFinishLaunching`, but SwiftUI installs its own menu **after**
that runs and wins. Verified live through the accessibility API against a
0.1.5beta build:

* the menu bar reads `Apple, astar, View, Window, Help` — **View** is
  SwiftUI's, and **Edit**, which `MainMenu` does build, is absent
* Help contains only `astar Help`, not the `Documentation` / `AJ7HR on QRZ` /
  `Report an issue` items `MainMenu.helpMenuItem` builds

So none of astar-1f7d's menu reaches a user, and the whole file is dead code
that reads as live. Its `Settings…` item was the reason the empty
`Settings { EmptyView() }` scene looked unreachable when it was not — that is
fixed at the source (`CommandGroup(replacing: .appSettings)`), and the About
panel now takes its contents from the bundle (`NSHumanReadableCopyright` +
`Resources/Credits.html`) precisely so it does not depend on which menu wins.

**Design:** decide between the two, do not leave both. Either express the menu
in SwiftUI `.commands` — which is the thing that actually owns the menu bar —
and delete `MainMenu.swift`, or find out why the AppKit install loses and make
it stick. The Help links are the user-visible loss: nothing in the app points
at the docs or at where to file a bug, which is the gap astar-1f7d was opened
to close in the first place.

### astar-2b71 — TX level graph stays flat on some built-in microphones
*P2 medium · bug · labels: audio, ptt, macos, cx:3* — **targeted at 0.1.5beta**

Reported by Rob against 0.1.3beta: on a MacBook Air using the built-in mic, the
TX meter and TX trace stay at the floor when keyed. The same build with a UCI150
on a Mac mini is fine, so it is device- or path-specific, not a general break.

Both TX renderers gate on the same flag — `MainPanelParts.swift` `VUMetersPane`
(`db: session.ptt ? meters.txDBHeld : -60`) and `LevelGraphView.swift`
(`tx: session.ptt ? session.meters.rawTxDB : -60`) — and `session.ptt` is
assigned only from the engine snapshot (`CallSession.swift`, `if ptt != snap.ptt`).
So a flat TX has exactly two causes: `ptt` never goes true, or it does and the
mic lane is delivering silence.

RULED OUT — do not re-derive this. The first theory was that a fresh install
seeded a UCI150 hardware profile on a machine with no UCI150 (the seeding bug
fixed in astar-1f7d), enabling serial and force-unkeying every poll. It cannot:
`SerialController`'s `pttSourceTick` closure guards `let client = self.client
else { return nil }`, and `nil` means "leave PTT alone this tick".

TWO SURVIVING MECHANISMS, and one observation separates them — when keyed, does
the TX bar brighten (its tint goes full opacity when `active`, i.e. `ptt` is
true) while still reading 0%, or does nothing change at all?

* Brightens but zero → the mic lane is producing zeros. The signed DMG has a
  different code signature than a source build, so macOS treats it as a separate
  app for microphone permission with its own TCC prompt and its own Privacy
  entry. Denied or dismissed, CoreAudio returns a stream of zeros rather than an
  error. `NSMicrophoneUsageDescription` and the audio-input entitlement are both
  present, so the prompt does appear — it just has to be accepted. Check whether
  the working Mac mini is running `just run` (authorized long ago) rather than
  the DMG.
* Nothing changes → half-duplex. `CallSession.swift` refuses to let VOX key while
  `receiving`, and on an Air the built-in speakers are physically coupled to the
  built-in mic — which is exactly what that guard exists to prevent. `receiving`
  is `snap.remotePTT || rxActivityGate.update(...)`, so ordinary far-end audio
  through the speakers holds VOX unkeyed indefinitely. Only bites VOX, not the
  on-screen hold-to-talk.

Pairs with the muted/silent-audio warning Rob asked for (hardware mute, zeroed
gains, AND denied mic permission are three causes with one symptom — a dead
meter). That warning would have diagnosed this on its own, so build them
together.

### astar-reflsync — the reflector search pane keeps old rows when the directory syncs while it is open
*P2 medium · bug · labels: macos, reflectors, ui, cx:1*

Found 2026-11-21 by the picture check's change checks (mobile stage 1a, Task 5). `ReflectorSearchPane` keeps its rows in `@State results` and re-runs the search on appear, when the query or filter changes, when the EchoLink list changes and when `allstar.index.count` changes, but never when the reflector directory changes. So a reflector sync that lands while the pane is open (the weekly refresh, or the first sync after a fresh install) does not reach the list until the pane is closed and reopened, or the query changes.

Fix: re-run the search when the reflector index changes, the same way the AllStar line already does, for example `.onChange(of: reflectors.index) { _ in refresh() }` (or a cheaper key, such as the feed's generated date and count, if comparing the index is slow). Then bring back a `directory-fills` change check drawn in the search pane (today it is drawn in Settings → Reflector directory, which reads the counts directly), and confirm it reports `changed`.

### astar-serialview — SerialView is unused; delete it or wire it up
*P3 low · chore · labels: macos, serial, cx:1*

`apps/macos/Packages/AstarUI/Sources/AstarUI/SerialView.swift` is not referenced anywhere in the app. Its doc comment says it "mirrors `DevicesView`", a view that no longer exists. Found 2026-11-21 in mobile stage 1a, Task 6: it is the only view that shows `SerialController`'s status, so the picture check's `serial-status-changes` change check draws it directly (`ShotCatalog.swift`), but no user can ever see it. The live readers of serial state are the config card's self-test row and `PollPolicy`.

Decide one way: either delete the view and move `serial-status-changes` onto a view a user does see (the config card's self-test row, given a status the render mode can reach without opening a port), or put it back into Settings where the serial status belongs, under the progressive disclosure the hardware notes ask for. Either way, fix or drop the `DevicesView` reference.

### astar-shotload — the picture check can misdraw a screen when the Mac is very busy
*P3 low · bug · labels: macos, tests, cx:2*

`just app-shots-check` waits for each screen to hold still (two pictures 0.15 s apart, after 0.4 s) and, since 2026-11-23, for the directory syncs a state starts. Under heavy load, with load averages of 50 to 140 from other builds, three other failures still turned up, each once: in 12 full checks, `settings-favorites-dark` with everything from the favorite's row down shifted (42,540 pixels); in 10 more renders with 24 busy loops running, the `bluetooth-status-changes` change check reporting WRONG. Rendering only the two Favorites pictures 80 times under load, 3 came out with the favorite's node number drawn one point higher in its field. Another 440 renders of the same two pictures did not reproduce it, and on a normally loaded machine none of them has been seen.

The Favorites section reads its rows synchronously, so this is not a late load. The shift looks like the `List`'s row (an `NSTableView` row holding text fields) being measured differently when the first layout pass is slow. A quick test of laying the view out once more at a different width left all 200 pictures identical to the reference, but so did a test with the same wait and no relayout, so neither is proved. Before changing the renderer, find a way to reproduce it on demand (the `--render-shots` run, with many busy loops, is the closest so far), then fix the cause in `ShotRenderer`, not with a tolerance. Found in mobile stage 1a, Task 9.

Three more were seen in December 2026, with other builds running, and each was gone on the next run:

- `config-card-bluetooth-light`: "Desk headset" drawn about a point lower in its field (1,666 pixels).
- `mic-analyzer-light` came out different once.
- The whole run stopped with "activation policy is not .prohibited; refusing to make a window". That is the guard in `ShotRenderer.show`, and it happened at least twice. The cause isn't known.

### astar-e2b9 — D-Star per-network audio profile
*P3 low · feature · labels: network, dstar, audio*

What is left of the D-Star light-up. The network itself shipped: `Network.dstar`
in the switcher (gated on a ThumbDV being attached), the reflector-name +
module dial field resolving through the directory's 944 D-Star rows, the
talker-callsign and slow-data display, and full transceive through the engine's
existing DExtra path. See `docs/app/design/reflector-directory.md` §5b.

The gap is audio: M17 carries its own TX chain (`M17AudioOverrides` — noise
reduction, compression, TX trim, input gain, pushed on dial and restored on
teardown), and D-Star runs on the shared chain with no equivalent. A vocoder
that is not codec2 wants its own levels; this is where they would live. Mirror
`pushM17TxOverrides`/`restoreStandardTxProcessing`, and give it the same
progressive-disclosure treatment in Quick settings.

**The loudness reported on air 2026-08-28 was NOT this item.** It looked like a
missing per-network level and it was a plain bug: `ConsoleSession`'s three
listener-side setters each had an IAX2 arm and an M17 arm and no D-Star arm, so
the operator's volume never reached a D-Star session at all and it played at the
router's unity default. Fixed in 0.1.8beta and pinned by
`the_listener_side_preferences_reach_a_dstar_session`.

What remains here is genuinely the TX side: D-Star still has no equivalent of
M17's `M17AudioOverrides`. If a per-network RX trim turns out to be wanted on
top of the now-working shared control, measure first — compare `rxDB` on a
D-Star reflector against an AllStar node and an M17 reflector carrying
comparable speech, rather than picking a constant that happens to suit one QSO.

### astar-d4c2 — Accessibility phase 2.5: remaining P2s (focus, menu-bar state, color-only tint, canvas values, contrast)
*P2 medium · task · labels: a11y, cx:2*

**Design:** The audit P2s not covered by phases 1-2 (see
docs/superpowers/reviews/2026-08-05-accessibility-audit.md): F8 focus
management (`@FocusState` + `.defaultFocus` on the node field when idle;
focusable PTT with `.onKeyPress`); F9 menu-bar item (live
accessibilityLabel/toolTip tracking `updateIcon` — "astar — transmitting"
etc.; decide the AXShowMenu story for the right-click menu); F11 menu-bar
tint is color-only (vary the mark per state, not just hue — needs a design
pass, ties to astar-3f57's tint system); F12 talk-timer text ("1:40") next
to the 8 pt dot; F14 canvas accessibilityValues (level-history summary in
dB, FFT hidden or summarized, Mic Analyzer exposes detectedPeaks); F16
contrast pass, what is left of it: promote the instructional captions that
still use `AstarTone.tertiary` to `AstarTone.secondary`, and look at the app
over a white desktop with Increase Contrast. The other half of F16 is done:
status words use `AstarColor.goodText`, `warnText` and `badText`, and
`DesignTokenTests.testStatusTextIsReadable` holds them to 4.5 to 1. The
prompt in an empty Mac text field (`AstarColor.prompt`) is one fixed grey per
appearance, with no darker or lighter variant for Increase Contrast: give it
one. Phase 1 = astar-a9c3
(closed 2026-08-05), phase 2 = astar-b167 (closed 2026-08-05).

### astar-f92a — Accessibility phase 3: Dynamic Type, contrast + gui-rs platform decision
*P3 low · task · labels: a11y, gui-rs, cx:3*

**Design:** The audit's P3 tail: fixed caption2 sizes vs Dynamic Type,
muted-on-translucent contrast checks. Reduce Motion is done: the app's
animations ask `AstarMotion` first, and the dialpad's key flash holds for a
moment instead of fading. Plus the PLATFORM decision to track: gui-rs (iced 0.14,
no accesskit in the tree) exposes NO accessibility tree — NVDA/JAWS/Orca
see one opaque canvas. Options when picked up: track iced's AccessKit
integration, contribute, or document the limitation and point
screen-reader users at the Mac app. Details in the audit doc.

### astar-8c4d — Ship libcodec2 with the app so M17 works without Homebrew
*P2 medium · task · labels: m17, cx:2* — **targeted at 0.1.4beta**

DIRECTION CHANGED 2026-08-17 (Rob): prefer **static linking** over the bundled
dylib this item was originally specced around, because of notarization. A
hardened-runtime binary will not load a dylib that is not signed with the same
Team ID, so a bundled `libcodec2.dylib` would have to be signed as part of the
app and re-signed on every build — and a Homebrew one on a user's machine is
both unsigned by us and usually absent. Static removes the load-time failure
mode and a runtime dependency from the DMG at once.

`astar-codec` already has both backends built (`crates/astar-codec/src/codec2.rs`):
`codec2-runtime` dlopens a system libcodec2, and **`codec2-static` links the
pure-Rust `codec2` crate** — NOT the C library. So the macOS job is close to
"turn the existing feature on for the app build and verify M17 lights up on a
brew-less machine", not "vendor and sign a dylib".

Neither feature may enter a default feature set — that rule stays (it is what
keeps a plain `cargo build` LGPL-free). Enable it for the shipped app build
specifically.

macOS licensing is fine: the `codec2` crate is `LGPL-2.1-only AND MIT`, and
LGPL's relink requirement is satisfied by astar's complete public AGPL source.
Static linking LGPL into a *proprietary* binary is the restricted case, which
this is not.

iOS is a DIFFERENT answer and is NOT unblocked by this — see `iax-e5d9` in
`docs/BACKLOG.md`. That SPDX expression is `AND`, not `OR`: both licenses apply
cumulatively, so there is no MIT-only path out, and LGPL is effectively
incompatible with App Store distribution. iOS M17 needs the clean-room codec,
not a different linkage strategy.

Original item follows.

From the iax-f2b8 final review: the spec's LGPL distribution story (bundle
`libcodec2.dylib` in astar.app/Frameworks, dlopen it) has no implementation —
astar never calls `setCodecDirs`, so M17 lights up only on machines with a
Homebrew libcodec2. Fix: build/vendor the dylib into the app bundle (build
script step), call `session.station.setCodecDirs([bundleFrameworksPath])`
at Station init, and verify m17Available flips on a brew-less machine.
Blocks distributing M17 builds to anyone else. gui-rs equivalent: ship the
dylib beside the exe / document the path (its own sub-decision).

### astar-6f1b — M17 UX polish + gui-rs callsign parity gaps
*P3 low · task · labels: m17, ux, cx:2*

Consolidated from iax-f2b8 reviews: (1) gui-rs has NO surface to edit a
committed callsign (Mac has the Settings field) — violates every-feature-
everywhere; add a Quick Config field. (2) Mac callsignDraft resets on picker
flip mid-type (discards untyped text). (3) uppercase-on-keystroke cursor
jump note (both platforms). (4) M17 connect failures use plain seam wording
(map to friendlier text like AllStar's connectFailureMessage). (5) Swift
M17Dial: document + test the IPv6 fail-closed rule (gui-rs side already
does). (6) hide/disable VOX controls while M17 active until the engine
mirrors input_level_db (iax-e2c8 item 6). (7) network-switch animation
shipped on Mac 2026-08-03 (work/astar-anim); gui-rs look-and-feel parity
pending.

### astar-e7b3 — YSF network: Network.ysf light-up (YSF reflectors)
*P4 backlog · feature · labels: cx:3, ysf*
**Blocked by:** iax-e8a4 (YSF engine backend)

**Design:** Undesigned placeholder per Rob 2026-08-03: System Fusion YSF
reflectors as a switcher network (KC-Wide: US-KCWIDE YSF32453 /
US-XLX458 YSF28054). Same AMBE+2 vocoder gate as D-Star/NXDN — inherited
from the engine item. Also the practical route to Wires-X rooms (astar-a3c9).

### astar-a3c9 — Wires-X reach: via YSF-bridged rooms (native protocol is closed)
*P4 backlog · feature · labels: cx:2, ysf*
**Blocked by:** astar-e7b3 (YSF light-up)

**Design:** Undesigned placeholder per Rob 2026-08-03: Yaesu's Wires-X
protocol is proprietary/closed — no native client is realistic. The
practical path is YSF reflectors bridged into Wires-X rooms (e.g. KC-Wide's
YSF28054 ↔ Wires-X room 28054), so this item is likely UI sugar over the
YSF network (labeling/directory awareness of bridged rooms), not its own
protocol. Decide when YSF lands.

### astar-b8e4 — NXDN network: Network.nxdn light-up (NXDN reflectors)
*P4 backlog · feature · labels: cx:3, nxdn*
**Blocked by:** iax-b9c2 (NXDN engine backend)

**Design:** `docs/design/nxdn-network.md` (was an undesigned placeholder per
Rob 2026-08-03: NXDN reflectors/talkgroups as a switcher network, KC-Wide TG
31313; same AMBE+2 vocoder gate as the engine item).

**Progress 2026-09-07 — RECEIVE IS BUILT.** `Network.nxdn` is in the
switcher: `AstarCore`/`AstarStation` gained `nxdnConnect`/`nxdnDisconnect`/
`nxdnAvailable`/`nxdnState`, the picker shows NXDN whenever a `ThumbDV` is
attached (the same hardware gate as D-Star/YSF), talkgroup rides in the dial,
and `CallSession.nxdnRadioID` (`nxdn.radioId`, digits only, `1...65519`) is a
third identity field beside the callsign and the DMR-shaped radio ID — see
the design doc's "The identity question is not closed" for why it is
separate and what is still open about it. Receive only: no PTT button is
offered, because the engine has no NXDN transmit path yet
(`iax-b9c2`).

**Verified: loopback and unit tests, bytes proven. Unverified: audio.**
Exercised through `astar-cli nxdn-listen` and the crate's own suites — not
yet against a live reflector. That checkpoint (KC-Wide NXDN TG 31313, with a
ThumbDV) is Rob's, not an agent's.

**Owed:** transmit (blocked on `iax-b9c2`'s Tasks 9–10, in turn fenced on the
YSF parrot round-trip check), and the still-open decision on whether the
`1...65519` range check should move into the engine so every caller gets it,
not just this app.

### astar-d9c4 — DMR network: Network.dmr light-up (talkgroups on masters)
*P4 backlog · feature · labels: cx:3, dmr*
**Blocked by:** iax-d4f7 (DMR engine backend)

**Design:** `docs/design/dmr-networks.md` — and read the "directory system
slug is not the engine family slug" correction there before touching the
picker.

**Progress 2026-09-07 — RECEIVE IS BUILT.** `Network.dmr` is in the switcher:
`AstarCore`/`AstarStation` gained `dmrConnect`/`dmrDisconnect`/`dmrAvailable`/
`dmrState`, the picker shows DMR whenever a `ThumbDV` is attached (the same
hardware gate as D-Star/YSF/NXDN), and the target is four parts —
`DmrDial`'s `system:host[:port]/tg[/ts]`, defaulting the port to 62031 and the
timeslot to TS2. The directory's 185 DMR rows are grouped by `DmrFamily` via
`DmrDial.family(ofSystem:)`, which answers `nil` for "independent,
unrecognised" rather than guessing — most rows do, and every one of them is
still listed and still dialable. That last word became true on 2026-09-07:
until the whole-branch review the engine resolved `system` with
`DmrNetwork::from_slug` alone and refused all 185 rows as "unknown DMR
network", since no directory server name equals a family slug.
`astar_dmr::DmrNetwork::from_system_slug` is now the Rust twin of
`family(ofSystem:)` — same table, same order — and a name added to one belongs
in both. The master password is a per-system
credential. There is no BrandMeister control: the persisted consent flag
(`dmr.brandmeisterConsent`) exists, defaults off, and nothing in the UI sets
it, so BrandMeister masters stay out of the picker — this build cannot reach
BrandMeister at all, and a checkbox would have implied otherwise. Receive only: no PTT button is offered, because the
engine has no DMR transmit path yet (`canTransmit` is false for DMR).

**Verified: loopback, unit tests and the CLI. UNVERIFIED: the UI on screen.**
Nobody has watched the DMR picker, dial field, consent checkbox and last-heard
line with a `ThumbDV` attached and a master answering. That is the checkpoint
that needs a human and a dongle — `just dmr-parrot` on 127.0.0.1 is enough for
the link half of it, and TGIF is the only sanctioned live target. Until then
the app's DMR path is proven as bytes and unproven as an interface, which is
exactly the bar `docs/app/` holds UI work to.

**Owed:** the on-screen pass above; transmit (blocked on `iax-d4f7`'s Tasks
12–13, in turn fenced on the YSF parrot round-trip check); the BrandMeister
consent in-arg (`iax-e1d8`), without which the checkbox stays an intent the
engine cannot read; and richer talkgroup pickers — the app consumes a row's
per-system talkgroup list where the directory publishes one, and many rows
publish none, TGIF included (it has no server rows at all, so it is reached by
typing `tgif:tgif.network:62031/31313/2`).

### astar-f1c6 — Hams Over IP network: Network.hoip light-up (SIP/G.711)
*P3 low · feature · labels: cx:3, hoip*
**Blocked by:** iax-c9f4 (Hams Over IP engine backend)

**Design:** Undesigned placeholder per Rob 2026-08-03: Hams Over IP as a
switcher network (KC-Wide: extension 15135). SIP/RTP with G.711 — NO vocoder
problem (same codec family the engine already speaks), so after M17 this is
likely the cheapest new network. Dial surface = extension number; callsign/
extension credentials from HoIP account settings.

### astar-c7a1 — Hamlink light-up: wire Network.available to the engine capability + deferred switcher items
*P3 low · task · labels: cx:3, hamlink*
**Blocked by:** iax-b3d7 (SvxReflector engine client)

**Design:** When iax-b3d7 lands, flip the astar-9b3e scaffolding live: Swift
`Network.available` grows the session/capability parameter (gui-rs already
has `available(hamlink:)`; its boot-cached `network_available` needs a
refresh path if capability can appear post-boot), and the picker/badges
appear automatically. Must land WITH light-up (found in the astar-9b3e final
review, 2026-08-02): (1) favorites/recents write paths (`addFavorite`,
`recordRecent`, gui-rs `add_favorite`/`record_recent`) must stamp the active
network — today they default allstar, so hamlink-session saves would
mislabel and auto-switch would dial the wrong network; (2) status badge
needs isInCall/status gating so a remote hangup can't leave a stale badge
(Mac: `activeCallNetwork` is only cleared by `disconnect()`); (3) gui-rs
needs the connect-seam network dispatch + unsupportedNetwork mirror the Mac
has; (4) gui-rs badge derives from picker selection, valid only while the
picker is idle-only; (5) Swift segmented Picker binds the raw AppStorage
string — a stale-unavailable raw with >1 available renders no selected
segment; (6) address dials don't stamp `activeCallNetwork` (arguably
`.allstar`); (7) decide whether mid-call network switching should be
possible (today the picker is unreachable in-call on both platforms — the
spec's "switching while connected doesn't disconnect" holds vacuously).
Deferred minors riding along: unchanged-selection dials still persist
settings (spurious write, gui-rs); `connect(node:network:)` doc omits the
off-main-thread contract; `network_picker` fn lifetime style (dial.rs).

### astar-3f03 — Dialpad doesn't emit touch tones (DTMF) — investigate UI → engine DTMF path
*P1 high · task · labels: cx:2*

**Design:** Reported by Rob 2026-07-15: pressing dialpad keys in astar produces no DTMF touch tones (unclear yet whether the tone is missing on the wire, in local sidetone, or both — characterize first). Check: astar dialpad action wiring → Station/CallSession DTMF send → astar-lib DTMF frame emission (and any local tone playback). Deferred behind iax-42ce conference-mode work per Rob. 2026-08-02: characterized under iax-4b7a (see astar-lib BACKLOG/history): the tone IS synthesized, but (a) nothing over the C ABI pumped poll_announcements, so the auto-key stuck and queued digits never started — fixed for sequence sends, which are now the only path astar uses; (b) astar runs in-band DtmfMode while Asterisk/AllStar expects protocol frames from IAX clients — the likeliest on-air symptom; whether astar should select .protocolFrames is Rob’s on-air call; (c) in-band tones garble on slin16 (iax-8d2f). Remaining: Rob’s on-air decode test via the new compose-then-send dialpad (astar-7d21, merged 2026-08-02).

### astar-44c3 — iOS audio spike (M1 gate): own AVAudioSession + prove parrot loopback on a real device
*P1 high · task · labels: cx:3, ios*

**Updated 2026-11-20:** this is now Task 7 of the mobile stage 0 plan (notes site, `superpowers/plans/astar/2026-11-20-mobile-stage0-spikes.md`; design `superpowers/designs/astar/2026-11-20-mobile-clients-design.md`). The Skip spike that day also found that an iPhone build linking `AstarCore` failed on a missing IOKit symbol (`_IOIteratorNext`), which points at the USB serial code reaching the iOS engine slice; `ASTAR_SYS_FEATURES` in `bindings/swift/build-xcframework.sh` (spike branch only) leaves it out. This spike should confirm or clear that for the real app before anything else.

**Design:** GATES all iOS UI work. iOS builds+links but duplex audio is unproven: the engine is cpal-backed and NOTHING configures an AVAudioSession, which iOS requires before RemoteIO grants the mic (docs/design/ios-client.md §3). First approach, no Rust change: in astar iOS app layer configure AVAudioSession (.playAndRecord, mode .voiceChat, .defaultToSpeaker/.allowBluetooth), setActive(true) BEFORE constructing/connecting the Station; handle interruptions + route changes. Then dial parrot 55553 and confirm the loopback is AUDIBLE on a real iPhone (mic capture + speaker playback). Needs a real device + Apple Developer team for signing — the simulator cannot validate the RemoteIO mic path. If RemoteIO misbehaves vs a live session (sample-rate/buffer negotiation, BT SCO, route changes) escalate to the astar-lib iOS-audio ticket. Part of astar-1f8d.

### astar-734b — Vendor scripts trust stale xcframework caches (VENDOR_REV lies)
*P1 high · bug · labels: cx:2*

**Design:** Found 2026-07-11 debugging the 55553 reject: Tools/update-astarstation.sh and update-astarserial.sh only run build-xcframework.sh when the framework dir is ABSENT. A cached build in astar-lib gets re-copied forever while VENDOR_REV is stamped with current HEAD — so astar linked a pre-iax-866f core while claiming 3c7080e, and the 'fixed' app still sent the no-caps NEW (wire-verified via pcap). Second-order failure: the two Rust staticlibs then came from different rustc builds and collided on duplicate _rust_eh_personality at link. Fix: (1) astar-lib build-xcframework.sh (both swift and swift-serial) writes a BUILD_REV file (git rev + rustc version) inside the built xcframework; (2) astar update scripts rebuild when BUILD_REV is missing or != astar-lib HEAD or rustc -V differs; (3) VENDOR_REV is written FROM the framework's BUILD_REV, never from live git, so it cannot lie. Verify: touch a core commit, just vendor, confirm rebuild fires and VENDOR_REV matches; second vendor with no changes is a cheap no-op.

### astar-0217 — Friendly connect-failure messages (offline node shows useless error)
*P2 medium · task · labels: cx:2*

**Design:** Dialing an offline/unregistered node (e.g. 61057 on 2026-07-07) fails in the core's directory lookup (Asl3Error::NoRecords -> C-ABI IAX_ERR_RESOLVE = -6) and the popover shows "Couldn't connect: " + error.localizedDescription. StationError does not conform to LocalizedError, so localizedDescription is the useless Foundation default ("The operation couldn't be completed..."). The user gets no hint that the node is simply offline.

Fix (astar-only; do NOT touch vendored Packages/AstarStation sources — they are regenerated by `just vendor`):

- AstarCore: add a small, testable mapper `connectFailureMessage(for error: Error, node: String) -> String` (name/placement flexible — near CallSession.ConnectError is natural):
  - StationError with code IAX_ERR_RESOLVE (-6): "Node <n> wasn't found on the AllStarLink network — it's probably offline or not registered." (resolve failures can also be local DNS trouble, so keep the wording hedged, not "the node is down").
  - StationError with code IAX_ERR_PORTAL (-5): message pointing at AllStarLink account/credentials in Settings.
  - Any other StationError: use its `description` (carries "astarstation error <code>: <text>") — never localizedDescription.
  - CallSession.ConnectError and unknown errors: keep existing localizedDescription behavior (ConnectError already has good errorDescription).
  - The IAX_ERR_* constants come from the vendored C header via the AstarStation module; confirm they're visible from AstarCore (Station.swift uses them). If not importable, match on the raw code values with a comment naming the constants.
- MainPanel.swift connect catch (~line 798): errorText = connectFailureMessage(for:node:) instead of "Couldn't connect: \(error.localizedDescription)".
- Tests (AstarCore): resolve-code error maps to the offline wording containing the node number; portal-code maps to account wording; unknown StationError falls back to description; ConnectError.needsAccount unchanged.

Verify the exact current bad text once by constructing StationError(code:-6,...) and printing localizedDescription in a test, so the nugget log records the before/after.

### astar-0bba — vox slider test.
*P2 medium · task · **in progress** · labels: cx:2*

Add a VOX test that tests the vox background level and validates that the vox slider is above the background level.

### astar-1efc — gui-rs: WT credentials UI
*P2 medium · feature · labels: cx:2, gui-rs*
**Blocked by:** astar-2fde (closed)

**Design:** Web-Transceiver credentials pane: inherits whatever astar-2fde settles on Mac, i.e. auto-save plus a Test button that validates token minting. Uses the existing connect_wt seam method. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-43eb — DMG M2: Developer ID sign + notarize + staple
*P2 medium · task · labels: cx:2*

Follow-up to au-a360. Sign + notarize + staple the DMG for public distribution. Blocked on a paid Apple Developer ID (deferred until closer to release).

**Design:** Make the astar.dmg distributable to other Macs without Gatekeeper warnings. Builds on au-a360 M1 (Tools/make-dmg.sh produces an ad-hoc/unsigned arm64 DMG; CI green). M2 = real signing: codesign astar.app with a Developer ID Application cert + hardened runtime + the microphone entitlement (com.apple.security.device.audio-input); notarize the DMG via notarytool (Apple ID + app-specific password or an App Store Connect API key); xcrun stapler staple. Wire the signing identity + notary creds into Tools/make-dmg.sh (the M2 steps are already stubbed in its trailer comment) and into the GitHub Actions workflow as secrets. BLOCKED on a paid Apple Developer ID (Rob will obtain one closer to a release). Acceptance: astar.dmg downloaded on a clean Mac opens without 'unidentified developer'/'damaged' and passes spctl --assess.

### astar-651e — gui-rs: Windows verification pass 2 (end of phase 1)
*P2 medium · task · labels: cx:2, gui-rs, test, windows*
**Blocked by:** astar-22cf (closed)

**Design:** End-of-phase-1 Windows pass: full operating-set surface including tray/popover shell, WT credentials, and UCI150 serial PTT on the vendor CH34x Windows driver. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-6a8e — android: audio spike (M1 gate) - AAudio through cpal + foreground service + parrot loopback
*P2 medium · task · labels: android, cx:3*

**Updated 2026-11-20, and this replaces the paragraph below where they disagree:** the Android client is built with Skip (the Mac app's SwiftUI views and `AstarCore` compiled for Android and drawn with Jetpack Compose), not a Kotlin view layer over UniFFI. Rob accepted that route on 2026-11-20 on one condition, which this spike checks first: a release build must show under 5% late frames over 30 seconds of the live meters on a real phone. The Skip spike already showed the engine and `AstarCore` build and run on Android and hold a call on the device's own loopback, with audio switched off. What is left here is audio: `cpal`'s AAudio backend needs the app's Java context handed to native code (who supplies it under Skip is the open question), the microphone permission, and a foreground service that keeps receive audio alive in the background. Plan: Task 8 of `superpowers/plans/astar/2026-11-20-mobile-stage0-spikes.md` in the notes site; findings so far in `superpowers/notes/astar/2026-11-20-skip-spike-report.md`.

**Design:** Sibling gate to the iOS spike astar-44c3. Android pairs with iOS, not desktop: Kotlin/Compose view layer over the same Rust core, UniFFI already targets Kotlin. Spike proves low-latency duplex audio via Oboe/AAudio plus a foreground service keeping the connection and RX audio alive in background, demonstrated with parrot loopback on a real device. Mobile parity becomes its own roadmap once a spike passes. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-6c65 — Online node-name lookup: resolve un-named node numbers via the AllStarLink DB (cached)
*P2 medium · task · labels: cx:3, ui*

**Design:** WHY
Follow-on to astar-b13a: for node numbers the user hasn't named, show the callsign/name looked up from the AllStarLink node database, so 'numbers have names' even for un-favorited nodes.

WHAT (astar-side HTTP; metadata, not IAX2 — pp-c2bb allows astar's own HTTP for non-protocol data):
- Fetch the AllStarLink node directory (the public node list / astdb-style data from allstarlink.org) over HTTP; parse node -> callsign (+ location?).
- CACHE it locally (it's large — hundreds of thousands of nodes): persist to disk, refresh periodically / on demand; work offline from cache. Handle missing/failed fetch gracefully (fall back to the number).
- Plug into the NameResolver from b13a as a SECOND source: resolver order = saved favorite name -> cached AllStarLink name -> the bare number.

OPEN (brainstorm before building): exact data source/endpoint + format (full node-list download vs per-node query); cache storage + refresh cadence + size bounds; whether to show location too.

VERIFY: an un-named node shows its AllStarLink callsign in the dial menu / recents / connected header; works offline from cache; falls back to the number when unknown; saved favorite names still win.

### astar-70b9 — RX noise reduction: denoise the speaker path like the mic path
*P2 medium · task · labels: cx:3*

**Design:** Surface RX noise reduction end to end. DEPENDS ON iax-b1fe (core: adaptive NR on the OutputBus post-mix, Station::set_rx_noise_reduction + C-ABI - must merge in astar-lib first, then refresh vendored frameworks via just vendor). Design doc: docs/superpowers/specs/2026-07-06-rx-noise-reduction-design.md.
- Station.swift binding: setRxNoiseReduction(_:) (pattern setNoiseReduction).
- AstarCore: AudioSettings.rxNoiseReduction Bool default false (decode-with-default); StationDriving + CallSession.setRxNoiseReduction + push in applyAudioSettings; Setup override rxNoiseReduction: Bool? (nil = keep global - the astar-5c9a lesson) incl. apply + save-current paths.
- Quick Config: 'Noise reduction' switchRow in the Speaker card where the astar-76b9 comment marks the output-DSP home, same style as the mic's.
- gui-rs: rx_noise_reduction bool (serde default false) in AudioSettings + Option<bool> in Setup; slider/toggle surfaces with astar-f4d9.
FUTURE (deferred): per-call NR pre-mixer stays a core concern (see iax-b1fe note); no astar work.
VERIFY: TDD (applyAudioSettings pushes it; legacy settings decode false; Setup override applies/leaves; gui-rs round-trip + defaults). just ci green. Live: Rob toggles it on a hissy node and hears the floor drop.

### astar-a5c8 — gui-rs: Windows verification pass 1
*P2 medium · task · labels: cx:2, gui-rs, test, windows*
**Blocked by:** astar-f4d9 (closed)

**Design:** Linux-first development means Windows runtime behavior is verified in batches. Pass 1: whole-surface manual pass on Windows after the quick config panel lands - build, audio devices, connect, PTT, meters, persistence paths. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-b2dc — gui-rs: node-name lookup
*P2 medium · feature · labels: cx:2, gui-rs*
**Blocked by:** astar-6c65

**Design:** Resolve un-named node numbers via the AllStarLink DB with caching. Resolution and cache live in the Rust core so both clients share it; gui-rs contributes only the display wiring. Sequenced after astar-6c65 defines the core piece. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-b692 — gui-rs: talk timer
*P2 medium · feature · labels: cx:2, gui-rs*
**Blocked by:** astar-fda3 (closed)

**Design:** Port of the per-node TX-duration indicator, green to amber to red, to avoid repeater timeout. Phase math lives in shared Rust per the fat-core principle; sequenced after the Mac design settles in astar-fda3. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-c450 — gui-rs: serial/UCI150 PTT parity
*P2 medium · feature · labels: cx:3, gui-rs, serial*
**Blocked by:** astar-de0a (closed)

**Design:** Full hardware PTT parity via the serialport crate: port picker, RTS/DTR line selection with invert, COS sensing. Serial gets a small trait seam, PTT keying plus COS, with a fake for demos and a serialport-backed real impl so logic is testable without hardware. Linux uses in-kernel ch341; Windows needs the vendor CH34x driver documented. Last in phase 1 because it needs hardware in hand. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-dbcb — Expose always-on node controls (iax-a1fb): accept-calls + register toggles + multi-call list
*P2 medium · feature · labels: cx:2, node, ui*

astar-lib shipped the always-on concurrent node (iax-a1fb): one Station can dial out AND accept inbound AND register concurrently (N calls), via NEW additive C-ABI toggles iax_station_enable_inbound/disable_inbound (InboundConfig: bind, AnswerPolicy Auto/Manual, max_calls default 20) and iax_station_register/deregister, plus a multi-call snapshot (ConsoleState.calls / Swift Snapshot). The existing iax_station_set_mode still works as a non-breaking shim (no change needed to ship), so this is ADDITIVE. To expose: an 'Accept calls' switch (enable_inbound), a 'Register node' switch (register), Auto/Manual answer + answer()/reject() UI for inbound, and a calls list from the multi-call snapshot. Park alongside the config-UI rework; set_mode keeps current behavior working in the meantime. Ref astar-lib spec 2026-06-22-iax-a1fb-always-on-node-design.md; cutover iax-cb69.

### astar-fd98 — gui-rs: always-on node controls
*P2 medium · feature · labels: cx:2, gui-rs*
**Blocked by:** astar-dbcb

**Design:** Accept-calls and register toggles plus multi-call list, mirroring the Mac feature from astar-dbcb; the core API iax-a1fb already exists. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-6193 — gui-rs: mic analyzer + characterization + profiles (phase 2)
*P3 low · feature · labels: cx:5, gui-rs, phase2*

**Design:** Phase 2 analysis suite, deliberately undesigned for now. Port of the Mac mic analyzer, characterization flow, and per-mic profiles; analysis math belongs in shared Rust. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-99e6 — gui-rs: level graph (phase 2)
*P3 low · feature · labels: cx:2, gui-rs, phase2*

**Design:** Phase 2 analysis tool, deliberately undesigned for now. Port of the Mac level graph; level history buffer belongs in shared Rust. Design: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-d0df — Quick settings: only show 'Save changes' when the config is actually dirty
*P3 low · chore · labels: cx:2, ui*

The 'Save changes to <config>' button in Quick settings always shows even when nothing has changed vs the saved config. Show (or enable) it only when the live settings differ from the active setup's saved values (a dirty check over devices/gains/mic/VOX), so it's not misleading. Operator-suggested during the device-persistence debugging.

**Design:** QuickConfigView: the Save button (setups.saveCurrentToSelected) is gated only on selectedEditableSetup != nil. Add a 'dirty' computed check comparing the live audio state (audioStore / session) against the active Setup's saved fields (inputDevice, outputDevice, gains, compression, noiseReduction, vox, micProfileID) and only show/enable the button when they differ. Consider a SetupController.hasUnsavedChanges(for:) helper in the app layer (or a pure comparator testable in AstarCore).

### astar-e396 — gui-rs: call spectrum (phase 2)
*P3 low · feature · labels: cx:3, gui-rs, phase2*

**Design:** Phase 2 analysis tool, deliberately undesigned for now. Port of the Mac call spectrum; FFT axis math and trace state belong in shared Rust per the fat-core principle. Design when phase 1 operating set ships: docs/superpowers/specs/2026-07-01-gui-rs-parity-roadmap-design.md

### astar-bgline — The analyzer's background line reads high, and the threshold line is peak-held
*P3 · polish · labels: app, engine, audio*

The threshold line is exact for tones since the display and the detector
share one sinusoid normalisation (`bin_dbfs`). Two things are still not the
detector's own numbers: (1) the grey background line is the one-second mean
of the DISPLAY spectrum's scan-band median — a 2048-point FFT max-folded into
log bins and peak-held — so for broadband noise it sits several dB (roughly
9 dB from resolution alone, before the fold and the hold) above the floor
the detector's up-to-16384-point FFT measures; (2) the display peak-holds
(800 dB/s decay) while `characterize` averages a 1.5 s capture, so a held
transient can sit visibly on the threshold line and still not be notched.
The honest fix for both: have the monitor/characterize path return the
detector's own per-bin floor and, for a capture, its per-bin levels in
`bin_dbfs` units, and draw those; then the background line is the detector's
and the markers can be drawn from the same numbers the decision used.

### astar-micorphan — a saved config's mic-profile "+" saves to the library, not to that config

*P3 low · bug · labels: macos, ui, cx:2*

`MicCharacterization.save(now:)` always calls `session.saveMicProfile` +
`session.setMicProfileSelection` — it writes the new profile into the library
and applies it to the LIVE session, never into whichever `Setup` triggered the
characterization. That has been true since mic profiles existed; harmless
while the only way in was a same-meaning `Analyze…` link that didn't imply
"for this config." Since the mic-profile "+" work put a "+" directly on
`ConfigCard.micProfileRow`'s own Profile picker (`SetupsView.swift`), though,
it now reads as "add one to THIS config" — and pressing it silently applies
the new profile live while leaving that config's own `micProfileID` wherever
it already was. Fixing it means either teaching `save` which `Setup` (if any)
initiated the characterization, or having the config-row "+" follow up with
its own `micProfileID` edit once `save` returns. Not fixed here — flagged to
the owner separately.

### app-record-minors — smaller follow-ups to recording in the macOS app
*P3 · task · labels: macos, record, cx:2*

From review of `work/recording`:

- Space on a focused **Record** button keys PTT instead of toggling the
  recording, as it already does on a focused **Disconnect**. Decide whether
  Space should stay PTT everywhere in the call card, and make VoiceOver users
  aware of it.
- With **Always record** on, redialling the same network straight from
  answered to answered (no hang-up seen by the poll) records nothing for the
  new connection.
- Pressing **Record** during a cross-network redial names the file after the
  network being dialled rather than the one still connected (cosmetic).

### astar-sstv-overlay — text on a sent picture, templates and replies
*P3 low · feature · labels: macos, sstv, cross-platform, cx:5*

Send Picture (`docs/site/macos/sstv.md`, "Sending a picture") sends the image as
it is. Most SSTV programs let you write on it first, because a picture usually
carries the sender's callsign. Left out of the first version on purpose:

- **Callsign and text on the picture.** A line or two drawn over the image,
  starting with the callsign from Settings → Operator. The text goes on after
  the image has been fitted to the mode, so it stays sharp and is never cropped
  by Fill. The preview must stay exactly what is sent, so the drawing belongs in
  the engine beside `prepare_picture`, where the later clients inherit it.
- **Templates.** A saved layout (text, position, colours) to pick from the
  sheet, such as one for calling CQ and one for a reply.
- **Replies.** Send a received picture back with a report on it, or set it small
  in the corner of your own, starting from the gallery or the picture card.

None of this changes the rules for sending: only the sheet's Send button sends,
and the transmit time-out covers it. The iOS, Android and `astar-uiclone`
clients owe Send Picture itself, and this after it.

### astar-wizard-windows — the setup wizard on the Windows/Linux client

`docs/FEATURES.md` marks the setup wizard "paused" for Windows/Linux, which is a
parity defect owed to the `astar-uiclone` replacement rather than to Iced. The
wizard's rules (which steps, what each page saves, what the Ready page says,
which networks are offered) already live in AstarCore's `SetupWizard` folder,
so the replacement client needs views over them and no new logic.

### astar-wizard-ios — the setup wizard's iPhone views

The wizard's logic is in AstarCore and is shared with iOS. What is missing is
the iPhone views: the macOS ones in `apps/macos/Packages/AstarUI/Sources/AstarUI/SetupWizard/` rely on
the menu-bar window, the UCI150 and Bluetooth button steps, and the dongle
page, none of which an iPhone has. The iPhone version drops those steps, keeps
callsign, sound, networks and the per-network pages, and shares the same
Keychain stores and the "never connects, never transmits" rule.

### astar-radioid-talker — show the talker's name under the callsign

The RadioID database now downloads (Settings → RadioID database), but nothing reads it yet. Show the talker's name under the callsign on DMR and NXDN calls through `iax_radioid_lookup_*`. The lookup handle must be reopened, or its cache invalidated, after a sync or Remove, because the Settings calls go by path.

### astar-radioid-ownid — find your own radio ID from your callsign

In Settings → DMR and NXDN, look up your own ID in the downloaded database from your callsign. When the callsign holds several IDs, offer a picker.

### astar-phone-dstar — D-Star on the iPhone needs a path that avoids `ambe-hw`
*stage 2*

Stage 1b's iPhone engine leaves out D-Star, YSF, NXDN and DMR. Each pulls astar-codec's `ambe-hw` (the ThumbDV driver), which pulls the `serialport` crate, whose port enumeration calls IOKit; iOS has none, so the app fails to link on `_IOIteratorNext` and nine more symbols. `dstar-soft-ambe` goes with them because it turns `ambe-hw` on. The design wants D-Star on the iPhone. Separate the software D-Star path (Bruce Perens' vocoder) from `ambe-hw`/IOKit, so a phone slice can carry `dstar` with the software vocoder alone. YSF, NXDN and DMR stay out on the phone (AMBE+2 is hardware-only). See `bindings/astar-station/build-xcframework.sh`, the comment above `phone=0`.

### astar-phone-words — Mac-only wording shows on the iPhone

Text written for the Mac appears in the shared views on the iPhone: "This Mac's microphone", "Show in Finder", "Space bar", "Hold to Talk (Space)", "asks macOS for Bluetooth". The note under the P25 dial field says astar decodes P25 "on this Mac" (`inTestingDialCaption` in `MainPanel+Footer.swift`). Give each a phone wording (or hide it) behind the platform seam. Stage 2.

### astar-phone-wizard-steps — the phone wizard still offers the UCI150

The setup wizard's Sound and PTT steps on the iPhone still offer the UCI150, a USB radio interface the phone cannot drive. Drop it there. Stage 2; see also astar-wizard-ios.

### astar-phone-launch — `phone()` skips some of the Mac's launch work

The iPhone's `AppObjects.phone()` leaves out: the directory syncs and their index watches, EchoLink auto-login, the power observer, the VoiceOver announcer, the RadioID checks, the remoteKeys attach to `bluetooth.spec`, and pausing and resuming on `scenePhase`. The phone's spoken prompts are also a silent stub (`SpokenPrompt.swift`, under `#if !os(macOS)`): give it a real speaker. Decide for each whether the phone needs it, and add it. Stage 2.

### astar-phone-micdenied — a denied microphone permission dials, then fails unclearly

On the iPhone, when microphone permission is denied the call still dials and later fails with an unclear error. Ask first, and show a clear message with a way to Settings when it is denied. Stage 2. Related: the dead-mic note in astar-2b71's neighbours (denied permission is one of three causes of one symptom).

### astar-phone-files — file buttons are off on the iPhone until stage 4

The views that open or save files (config import and export, recordings, picture saves, "Show in Finder") are switched off on the iPhone. Stage 4 gives them the document picker and share sheet.

### astar-phone-skipbuild — AstarUI under Skip

Stage 3: build AstarUI with Skip for Android, and keep the meters, level graph and spectrum drawn directly in Compose (see the stage 1 item). The controls' Apple-only modifiers are together in `Controls/AppleControlSupport.swift`; `AstarSlider` needs Compose semantics there, so that TalkBack can read and move it. Check `AstarStepper` against Skip too: nobody has yet.

**Ask before shipping six of the Android icons.** Rob approved the icon table on 2026-12-25 except for the Android pictures of these six, which can be mistaken for something else. Find a better match for each and show him before the Android stage ships any of them:

- the Bluetooth push-to-talk button (`bluetoothButton` and its filled form): a tapping finger
- NXDN (`nxdn`): Android's "troubleshoot" picture
- System Fusion (`ysf`): plain bars, like a level meter
- the dashed circle (`circleDashed`): the same picture as the plain circle
- Call ended (`callEnded`): the same picture as the hang-up button
- Record (`record`): Android's "adjust" picture

### astar-phone-largetext — what is left to check of the iPhone's large text
*P3 low · task · labels: ios, a11y, tests, cx:2*

The faults this item listed are fixed (merged 2026-12-30):
the main panel fits the screen at every text size, a frequency mark that would
touch the next one is left out, and the mic analyzer's buttons, a mic profile's
name and an EchoLink call keep their words whole. `MainPanelWidthTests`,
`MainPanelLargeTextTests` and `SpectrumAxisTests` hold them there. What is left:

- On a screen 320 points wide, which is what Display Zoom makes of the smaller
  iPhones, the idle main panel is up to about 30 points too wide at the usual
  text size and the one above it. Both edges are cut off, the Settings gears
  included. `MainPanelWidthTests` measures 375 and 393 points only.
- Nothing is measured or drawn in a right-to-left layout.
- The touch tests measure these only at the default text size: the main panel's
  DMR row, vocoder hint and received picture, and the controls on their own.
- In a config card, the warning about a missing device runs on under its icon
  at the largest sizes, where the main panel's warnings keep clear of it.
- With VoiceOver at the accessibility sizes, touching the EchoLink status line
  says nothing. It is read together with the station's name instead.
- `PickerButtonsLayout` expects its label to be exactly one view, but
  `PickerButtonsRow` accepts any number. A label of two views would crash it.
- Nobody has tried any of this on a real iPhone, or with VoiceOver.

### astar-phone-links — plain links are too short for a finger on the iPhone
*P3 low · bug · labels: ios, a11y, cx:1*

A plain SwiftUI `Link` is about 19 points tall on the iPhone, and a finger needs
44. They are in the setup wizard, `ReflectorSearchPane` and `EchoLinkPane`. Give
them the height the other controls have (`AstarMetrics.touchTarget`).

### astar-shot-gaps — screens the picture checks don't draw
*P3 low · task · labels: tests, ui, cx:1*

No picture shows Settings → Mic Profiles with profiles in it, only the empty
list. The mic analyzer is drawn at 310 points on the Mac and with the largest
ordinary text on the iPhone, but not at an accessibility text size.

### astar-shot-textrow — a settings text row sometimes draws 1 point higher
*P3 low · bug · labels: tests, macos, cx:1*

On 2026-12-29 one run of `just app-shots-check` found 6 of 267 pictures changed:
the Operator, DMR and NXDN settings, light and dark. In each, a text field's
label and typed text sat about 1 point higher than in the reference. Two more
runs of the same build matched. The cause is unknown.

### astar-onchange — `onChange` deprecation warnings
*P3 low · chore · labels: macos, ios, cx:1*

The app still uses the form of SwiftUI's `onChange(of:)` whose closure takes one
value, in some 75 places. It has been deprecated since macOS 14 and iOS 17, which
are now the oldest systems astar runs on, so each use is a compiler warning. Move
them to the form that takes the old and new values, or none.

### astar-phone-callshot — `phone-call.sh` hangs on its screenshot

In `apps/macos/Tools/phone-call.sh`, the in-script `xcrun simctl io "$UDID" screenshot` hangs (the script gives up after 30 s). It may be reading stdin; try `</dev/null` on that command.

### astar-phone-shotdiff — `just phone-shots-check` blocks its own next run
*P3 low · bug · labels: tooling, ios, cx:1*

When a picture has changed, `compare-shots.py` leaves the difference images in
`apps/macos/build/phone-shots/current/phone/diff/`. The next run then stops at
once with "refusing …/current/phone: it holds diff", because the guard at the top
of `apps/macos/Tools/phone-shots.sh` allows only PNGs in that folder. Until it is
fixed, move `diff` away by hand. The Mac's `shots.sh` allows a `diff` folder that
holds only PNGs, and clears it with the old pictures; do the same here.

### astar-spectrum3d-android — the 3D call spectrum on Android
*P3 low · feature · labels: android, audio, ui, cx:3*

The Mac and the iPhone draw the last few seconds of the call spectrum in 3D
(`docs/FEATURES.md`, "Call spectrum"; `docs/site/macos/spectrum.md`). Android
draws its graphs directly in Compose (astar-phone-skipbuild), so it needs its
own drawing of the ridges, the 2D / 3D switch, and the Reduce Motion rule.

`SpectrumHistory` and `SpectrumPace` in AstarCore are shared and hold the ridges
and the live line. Every frame of the engine's becomes a ridge with a time of its
own (62.5 a second in a 16 kHz call, 31.25 from the mic analyzer's 8 kHz), read
through `txSpectrumFrames(after:)` and its two siblings; how far back a ridge
stands is its age. `CallSpectrum` in AstarUI has the rules for reading them,
such as what happens when the key goes down. The rest of the arithmetic is plain
Swift in `SpectrumRidges.swift`: where each line sits (`RidgeGeometry`), how the
lines step with Reduce Motion (`RidgeMoment`), how thick and strong they are for
how many there are (`RidgeStyle`), the corners of the still floor, and how many
points a line has. `RidgePalette` there has the colours, dark in both appearances, and says how
a line fades where it meets the floor. Move all that to AstarCore rather than
write it twice in Kotlin.

The Mac and the iPhone draw the ridges on the GPU with Metal (`RidgeMetal.swift`),
and fall back to SwiftUI shapes when they can't. Metal exists only on Apple's
systems, so Android starts with the shapes: `RidgeRenderer` picks them by itself
where there is no Metal, and `RidgeShapes` builds without it. They draw about 30 of
the ridges, chosen by number (`RidgeGeometry.shapeStride`); all 188 or 375 need a
GPU. Whether Android gets
GPU drawing of its own is for the mobile work to decide, once its cost there has
been measured.

Android also owes the four looks of Settings → Spectrum → 3D style (`RidgeLook` in
`CallSpectrum.swift`: Outlines, the default, Solid, Tinted and Dark lines) for both
graphs, and the picker with a sample picture for each (`RidgeLookPicker.swift`).
`RidgeShapes` already draws all four. Move `RidgeLook` with the rest.

The mic analyzer has the same 3D view (`docs/site/macos/mic-analyzer.md`), so Android
owes that one too. `MicSpectrumRidges` draws the call's ridges on a fixed scale of
−100 to −20 dBFS and puts the marks over them. `MicRidgeLayout` there says where each
mark goes, and `NotchMarker` which notches get a number. Both are plain arithmetic,
so move them with `RidgeGeometry`. `MicCharacterization` fills the history.

On the Mac and the iPhone both graphs can also be turned and looked at from higher
up or lower down, and Android owes that as well. `RidgeCamera.swift` is the maths to
share. It has the angle with its limits (`RidgeCamera`), and where a place in the
sound is on the picture at that angle (`RidgeProjection`), which the floor, the
labels and the microphone's marks go by. Its matrix hands the same to a GPU.
`RidgeAngle` in `RidgeTurning.swift` remembers the angle, and `RidgeTouch` there says
what each finger does. Turning needs GPU drawing: the shapes know only the usual
angle, so as long as Android draws with them it has no dragging and no button to go
back. A GPU that reports an error for a turned frame loses only the turning for that
run (`RidgeLoss` in `RidgeMetal.swift`) and keeps drawing the usual angle. One that
keeps the main thread waiting is given up, at any angle.

### astar-spectrum3d-angle-keys — turn the 3D graph without dragging
*P3 low · feature · labels: ui, accessibility, macos, ios, cx:2*

The 3D call spectrum and the mic analyzer's 3D graph can be turned by dragging only
(`RidgeTurningArea` in `RidgeTurning.swift`, AstarUI). Someone who uses a keyboard,
Switch Control or VoiceOver can't choose an angle. The one thing they can reach is
the button that goes back, and it is there only when the graph is turned already.

Give them a way to turn it left, right, up and down in steps. Two ideas: the arrow
keys while the graph has the keyboard focus, or a pair of sliders in Settings →
Spectrum. The steps go through `RidgeCamera.init(nearestElevation:turn:)`, which has
the limits, and are stored as a drag is. The drawing itself stays hidden from
VoiceOver, and Space must go on being push-to-talk while the graph has the focus.
When this lands, take the sentence about needing a mouse or trackpad out of
`docs/site/macos/spectrum.md`.

### astar-spectrum3d-angle-iphone — try the 3D graph's touches on a real iPhone
*P2 medium · task · labels: ios, ui, ptt, hardware, cx:1*

One finger moving sideways on the 3D graph turns it, two fingers change the height, a
double tap goes back, and one finger moving up or down scrolls the page
(`RidgeTouchRecognizer` in `RidgeTurning.swift`, AstarUI). All of that has been tried
in the simulator only, with made-up touches. There is no real iPhone to try it on yet.
Do these on one, on a listen-only call or with the engine's own test tones, so that
nothing goes on the air:

* **Real fingers.** Does the turn begin when you expect it to, after 10 points? Does
  the page scroll without a wait when the finger goes up or down? Do two fingers that
  land a moment apart count as two?
* **A call or a notification that arrives in the middle of a touch.** The graph should
  keep the angle it had, and the next touch should work as usual.
* **Push-to-talk held while another finger turns the graph, changes its height or
  scrolls the page.** Transmit has to begin when the thumb lands and end when it lifts,
  whatever the other finger does. Try the other order as well: a finger resting on the
  graph first, then the thumb on push-to-talk, and then lift the finger while the
  thumb stays down. Transmit must not end there. The test tool can't play that one: it
  mixes the two fingers up when the first to land is the first to lift. Fix
  `astar-pttcancel` before this check, and do it on a node with no radio.

### astar-spectrum-tx-picture — sending a picture can leave the last over's red trace on the 2D graph
*P3 low · bug · labels: audio, engine, sstv, cx:2*

Found by reading the code, not reproduced. The engine's transmit spectrum
analyzer forgets the last over when the transmit gate opens (`MicSlot::set_gate`
in `crates/astar-audio/src/router.rs`). Sending a picture goes another way:
`Manager::key_for_picture` (`crates/astar-iax/src/manager.rs`) keys the call but
leaves the microphone's gate shut, so with VOX off the analyzer is neither
cleared nor fed. The app sees the call keyed and draws the analyzer's held peaks,
so the red 2D trace would stand still on the last voice over for the whole
picture. The 3D graph gets no new lines from it. Only the graph is wrong, not
what is sent.

Reproduce it in a test first. Likely fix: have `key_for_picture` call
`SpectrumAnalyzer::forget_sound` on the routed mic's lane, without opening the
gate.

A rarer case of the same kind: the gate does not clear the analyzer when VOX
pre-roll is on, because the analyzer then hears the microphone all along. If
pre-roll is switched on between two overs less than about 0.25 seconds apart,
the end of the first can still show at the start of the second.

### astar-spectrum3d-slow-drawable — a slow drawable that does arrive keeps the 3D graph on the GPU
*P3 low · bug · labels: ui, macos, ios, cx:1*

Found by reading the code, not reproduced. `RidgeSurfaceDriver` in
`RidgeMetal.swift` (AstarUI) waits on the main thread in two places, and
push-to-talk waits with it. If `waitUntilScheduled()` takes 0.5 seconds or more,
the graph switches to drawing with shapes on the processor. `nextDrawable` is
timed too, but only counts as too slow when it returns nothing. One that takes
0.5 seconds or more and then does return a drawable changes nothing, so the graph
can hold up the main thread like that again and again. Treat it like the other
long waits: show that frame, then switch. The tests' stand-in screen
(`RidgeMetalTests`) can already make a refusal slow; it needs the same for a
drawable it does give.

### astar-phone-analyzer-after-call — on the iPhone, the mic analyzer may not start when a call ends
*P3 normal · bug · labels: ios, audio, cx:1*

Found by reading the code on 2026-12-27; not proven, because it needs a real
iPhone. When a call ends by itself, `CallSession.poll()` gives the phone's audio
session back (`endCallAudio()`) before it opens the microphone for an analyzer
that was waiting (`openWaitingMicMonitor()`). With no audio session the
microphone probably does not open, and the analyzer shows "Couldn’t open the
microphone. Is it busy or unplugged?" instead of starting. Check it on a phone,
then give the analyzer an audio session of its own.

### astar-micmonitor-retry — a microphone that failed to open is not tried again for a second holder
*P3 low · bug · labels: audio, cx:1*

Found by reading the code on 2026-12-27. The Mic Analyzer and the VOX test share
one microphone through `CallSession.monitorRetain`, which opens it for the first
holder, and again only if a later one names a different device. When opening
fails, `monitorInput` is left `nil`, which is also how System Default is written.
A second holder asking for System Default therefore looks like it wants what is
already open, and nothing is tried. Remember that nothing is open separately from
which device was asked for.

### astar-narrowband-images — telephone-quality calls gain a mirror image above 4 kHz
*P3 low · bug · labels: audio, engine, cx:3*

When a call arrives at 8 kHz, the engine brings it up to its own 16 kHz with
`Resampler1` (`crates/astar-audio/src/resample.rs`), which draws straight lines
between samples and has no filter. That leaves a mirror image of the voice above
4 kHz. Test tones through the resampler and the real analyzer measured it: a
3 kHz tone at -14 dBFS leaves -21 dBFS at 5 kHz, a 2 kHz tone at -12 leaves -27
at 6 kHz, and a 1 kHz tone at -11 leaves -39 at 7 kHz. The call spectrum shows
it to the right of the 4k mark. Whether it can be heard as harshness hasn't been
checked by ear. A low-pass or polyphase step up would remove it; measure the
added delay and processor cost.
