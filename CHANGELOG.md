# Changelog

Notable changes to astar. Newest first.

Since `0.1.1beta` there is a signed, notarized macOS `astar.dmg` on the
[releases page](https://github.com/rcludwick/astar/releases/latest); everything
else is still built from source. Versions stay on `beta` until the client has
had a real sit-down-and-use-it pass on all three platforms.

From `0.1.10-beta` onward the version is real SemVer — `MAJOR.MINOR.PATCH-beta`,
with a hyphen. Everything up to and including `0.1.9beta` glued the
pre-release to the patch number, which sorts wrongly: `0.1.10beta` is newer
than `0.1.9beta` and a string comparison says the opposite. Shipped versions
are left as they were spelled.

## 0.1.39-beta — 2027-01-01

The 3D spectrum can be drawn in four styles, astar tells you when a newer version is
out, and a D-Star over is picked up again after a gap.

### Added

- **Four styles for the 3D spectrum.** Settings → Spectrum → 3D style has a small
  picture of each one. Outlines is how the graph has looked until now, and it stays the
  default. Solid fills the hills with color, Tinted fills them more faintly, and Dark
  lines fills them and draws dark stripes along them. The mic analyzer's 3D graph uses
  the same style. See
  [Choosing the 3D style](https://rcludwick.github.io/astar/macos/spectrum/#choosing-the-3d-style).
- **A notice when a newer version is out.** A small Update button appears beside the
  version at the bottom of the main window. It opens that version's page on GitHub, and
  astar installs nothing by itself. astar reads the list of releases from its website
  about once a day, and sends nothing about you or your station. To turn it off, use
  Settings → Updates. See
  [New versions of astar](https://rcludwick.github.io/astar/macos/updates/).

### Changed

- **The installer window has large icons.** astar is on the left, and an arrow points to
  the Applications folder on the right.
- **Some of the sound work asks macOS to run ahead of other programs.** This covers
  D-Star calls, conference mixing, recording and part of playback. It is meant to help
  when the Mac is very busy.

### Fixed

- **You hear the rest of a D-Star over after a gap.** When the network dropped out for
  more than about half a second in the middle of an over, astar stayed silent until the
  next person talked. Now it plays the rest if the sound comes back within 10 seconds. A
  recording of that over is saved in two parts.
- **PTT works with a programming cable plugged in.** With a UCI150 and a CH340 radio
  programming cable both connected, astar could pick the cable, and the button on your
  microphone did nothing. Now it passes over devices it can't key. See
  [Which device astar uses](https://rcludwick.github.io/astar/macos/hardware/#which-device-astar-uses).
- **The port you choose under Manual is the one astar uses.** It was ignored before. If
  that device is unplugged, or can't be used for PTT, the config's card now says so, and
  astar doesn't use another one in its place. With Manual on and nothing chosen, astar
  opens nothing and asks you to choose a device.
- **Changing the serial port settings no longer freezes astar.** On macOS 27, choosing
  Manual in a UCI150 config, or changing another setting in that box, could hang the app
  until you force quit it. Your first choice of Manual is also kept now.

## 0.1.38-beta — 2026-12-30

The peaks in the 3D spectrum stay tall when you look at them from higher up.

### Changed

- **The 3D spectrum keeps its peaks at full height as you drag it higher.** They used
  to sink and fill with color well before you were overhead. Now they look as tall as
  at the usual angle, with a dark surface between the lines, up to 80 degrees above
  the floor. In the last 10 degrees they flatten and take on their color, and from
  straight above the graph is the same waterfall as before. The mic analyzer's 3D
  graph has the same change. See
  [Looking from another angle](https://rcludwick.github.io/astar/macos/spectrum/#looking-from-another-angle).

## 0.1.37-beta — 2026-12-29

The Mac app gets a new look, you can drag the 3D spectrum to see it from another
angle, and a gear in the main window opens Settings.

### Added

- **Drag the 3D spectrum to look at it from another angle.** Drag left or right to
  turn it, up to 45 degrees each way. Drag down to look from higher up, until you are
  straight above and it reads like a waterfall. Double-click the graph, or click the
  small arrow in its corner, to go back to the usual angle. astar remembers where you
  left it, and the mic analyzer's 3D graph turns with it. This needs a graphics chip
  astar can draw with. See
  [Looking from another angle](https://rcludwick.github.io/astar/macos/spectrum/#looking-from-another-angle).
- **A gear opens Settings.** There is one at the top right of the main window, and
  one at the bottom left in place of the sliders button. ⌘, still works too.

### Changed

- **The 3D graph fills its space.** The frequency scale sits right under the floor,
  close to the bottom of the graph, and the drawing is taller. The mic analyzer's 3D
  graph has the same change.
- **Most switches, sliders, buttons, text fields and pickers have a new look.** Most
  pickers now open their list in the page, right under the row, instead of in a
  pop-up menu.
- **Status words are easier to read in light mode.** Green, orange and red text is
  darker. Dots, meters and fills keep their colors.
- **The mic analyzer marks a microphone whose name is shared.** astar can't tell two
  microphones with the same name apart, so it can't open either by name. The analyzer
  now shows a red outline and a triangle, and VoiceOver says so.

### Fixed

- **Advanced opens again** in Settings → AllStarLink, where you choose the sign-in
  method.
- **The mic analyzer keeps the microphone you opened it with** while astar is still
  looking for devices.
- **A received SSTV picture keeps its packets on a very busy Mac.** If decoding a
  picture took about a minute longer than usual, the picture was saved without the
  network packets it came from.

## 0.1.36-beta — 2026-12-27

The call spectrum gets a 3D view, and so does the mic analyzer. The microphone is
let go properly when an AllStar call ends by itself.

### Added

- **See the call spectrum in 3D.** Under Levels & Spectrum, the 2D / 3D switch in
  the corner of the graph changes it to a view of the last few seconds. The sound
  of this moment is a bright line at the front, and older sound moves back behind
  it, one line for every measurement astar makes (about 62 a second). Quiet sound
  is left out, so voices rise from a dark, still floor. Your Mac's graphics chip
  draws it, and the processor takes over by itself if it can't. 2D stays the
  default, and astar remembers your choice. See
  [The call spectrum](https://rcludwick.github.io/astar/macos/spectrum/).
- **Settings for the 3D view**, in Settings → Spectrum: how often the graph moves
  (30 or 60 times a second), how far back it goes (3 or 6 seconds), the noise
  floor below which nothing is drawn, and the colors (green for received and red
  for sent, or a rainbow from quiet to loud).
- **The mic analyzer in 3D.** A steady tone builds a wall from the front to the
  back, which makes it easy to tell from a voice or a knock. Each tone Analyze
  finds is marked by a see-through red sheet. The analyzer has its own page now:
  [The mic analyzer](https://rcludwick.github.io/astar/macos/mic-analyzer/).

### Fixed

- **The microphone is released when an AllStar call ends by itself.** When the
  other end hung up or refused a call you made, astar kept your microphone and
  speaker open. The mic analyzer then stayed blank. The analyzer now also says
  when a call is using the microphone, starts by itself when that call ends, and
  tells you if the microphone can't be opened.
- **The call spectrum's frequency marks are in the right places.** They stopped at
  3.9 kHz while the graph reached 7.9 kHz, so a 1 kHz tone looked like about
  690 Hz.
- **Peaks in received sound fall at the speed you set.** They used to fall too
  fast, so in 2D the green line now lingers longer than before.
- **M17 plays only the voice it can decode.** astar used to treat every M17
  stream as plain voice, so data or encrypted streams came out as noise. It now
  plays unencrypted 3200 bit/s voice and stays silent for everything else, and it
  still shows who is sending. This covers the Mac app and astar-server.

## 0.1.35-beta — 2026-12-22

A small release that makes M17 voice lighter on your Mac.

### Changed

- **The M17 voice codec does far less work.** astar's own Codec 2 now decodes
  speech about 19 times faster and encodes it about 7 times faster, so an M17
  call uses less of the processor. It should sound the same as before: speech
  you send is encoded to exactly the same bits, and what you hear differs only
  by rounding. The Codec 2 reference library is still there to compare with, in
  Settings → Vocoders. See
  [Vocoders](https://rcludwick.github.io/astar/macos/vocoders/).

## 0.1.34-beta — 2026-12-20

A small release that helps track down a setup wizard problem.

### Changed

- **The setup wizard logs how it opens your microphone.** On the Sound step,
  the "Say something" bar once stayed still with the AllScan UCI150 picked. It
  has not happened again, and the cause is not known yet. The wizard used to
  hide an error from opening the microphone. It now writes the microphone's
  name, whether macOS allows access, and any error to the Mac's own log. To
  read it, run
  `log show --last 30m --predicate 'subsystem == "astar" AND category == "wizard-level"'`
  in Terminal. The log stays on your Mac, and no sound is recorded in it.
- **The Mac app's screens moved into shared code.** They now live in a package
  that a future iPhone app can use too. They should look and work exactly as
  before, so if something looks different, please report it. There is no iPhone
  or Android app to download yet.

## 0.1.33-beta — 2026-12-19

M17 voice now runs on astar's own Codec 2, so M17 needs nothing extra
installed. DMR gets a talkgroup picker, astar finds plugged-in vocoder sticks
by itself, and a new setting keeps a copy of the RadioID database.

### Added

- **A talkgroup picker for DMR.** Beside the talkgroup field there is now a
  button that lists the network's published talkgroups by name, with a search
  box when the list is long. Each network's list comes from the hamcall-db
  directory (TGIF's included) and is kept on your Mac for a week. The last 10
  talkgroups you connected with on a network sit at the top, and picking a
  network can fill the field with the one you used last. See
  [DMR](https://rcludwick.github.io/astar/macos/dmr/).
- **Vocoder sticks are found automatically.** Settings → Hardware and the setup
  wizard's dongle page list the sticks plugged into this Mac, and you choose
  one right there. A xombe stick on its own USB identity is trusted as soon as
  it is plugged in; any FTDI-based stick still waits for your **Use This
  Stick** click, because opening the wrong FTDI device can key a radio.
- **Settings → RadioID database.** One switch, off until you turn it on,
  downloads RadioID.net's list of DMR and NXDN ID numbers and keeps it fresh
  (daily, weekly or monthly). astar does not ship the list; your Mac fetches
  it from RadioID.net. Showing names next to the numbers you hear comes in a
  later release. See [RadioID database](https://rcludwick.github.io/astar/macos/radioid/).

### Changed

- **M17 uses astar's own Codec 2 by default.** astar now carries its own
  Codec 2 3200 vocoder, so M17 voice works with nothing else installed. The
  Codec 2 reference library is still available as a choice in Settings →
  Vocoders (and `[vocoder] m17` in astar-server's `node.toml`), for anyone who
  wants to compare. A steady tone, such as a test tone or a carrier hum, keeps
  its level through the new codec instead of fading. See
  [Vocoders](https://rcludwick.github.io/astar/macos/vocoders/).

### Fixed

- A DMR talkgroup list that arrives late, or a server whose list has moved,
  no longer leaves the picker empty.

## 0.1.32-beta — 2026-12-18

Two more vocoder sticks: the DVstick 33, and the xombe stick. A new Settings →
Hardware section lists the sticks astar has found and lets you choose which
one it uses.

### Added

- **DVstick 33 (AMBE-3003) support.** A DVstick 33 is now trusted like a
  DVstick 30, and each of its three channels can serve a call. Settings →
  Vocoders shows the stick and its channels, and astar-server enrols it with
  `vocoder add` the same way.
- **xombe stick support.** A xombe stick (a Raspberry Pi Pico 2 running the
  xombe-stick firmware, which you supply) works in every mode a DVstick 30
  does: D-Star, DMR, System Fusion and NXDN. astar recognises it by its USB
  identity and never opens it at 1200 baud, the speed that would reboot it
  into its bootloader. astar does not ship or download the firmware.
- **Settings → Hardware chooses the stick.** The section lists every stick
  that has been added, with its kind, and a picker. **Automatic** (the
  default) tries a DVstick 30 first, then a xombe stick, then a DVstick 33,
  then a xombe 3003 build. If the stick you chose is unplugged, astar uses
  Automatic and says so in that section, and goes back to your stick when it
  returns. The choice belongs to this Mac and is not exported with a config.
  astar-server has the same choice as `[hardware] vocoder_stick` in
  `node.toml`. See [Hardware](https://rcludwick.github.io/astar/macos/hardware/).

### Fixed

- A DVstick 33 no longer misses its first command: enrolment now asks at
  921 600 baud first.
- A vocoder channel that is handed to a new call throws away replies still
  owed to its last one, so the new call never hears a fragment of the old.

## 0.1.31-beta — 2026-12-17

A setup wizard for a first launch, a test card for Send Picture, and Robot 36
pictures that now decode after a link has stretched them. Sending a picture is
now marked experimental.

### Added

- **A setup wizard for the macOS app's first run.** On a first launch with no
  AllStarLink account saved, astar now opens a wizard that asks for what it
  needs one step at a time: your callsign, your sound, how you key up, then the
  networks you want, each with its own page, and the vocoder dongle if one of
  them can use it. Every step can be skipped, and a closing page says what was
  saved for each network. Anyone can open it from Settings → Set up astar….
  It never connects to a network and never transmits; a Test button sends
  something only when you press it, and passwords go to the Keychain alone.
  The Windows/Linux client is paused and does not have it.
- **Use Test Image in Send Picture.** The Send Picture sheet can load a test
  card drawn at the chosen mode's exact size: colour bars, grey steps, fine
  lines, your callsign and the mode's name. The preview shows it before
  anything is sent.

### Changed

- **Sending a picture is marked experimental.** Send Picture is new and has
  had little use on real nodes and nets, so the Show Send Picture switch, the
  SSTV card on a call and the Send Picture sheet all carry an **Experimental**
  tag, and the [docs](https://rcludwick.github.io/astar/macos/sstv/#sending-a-picture)
  say so. Nothing about how it works has changed: it is still off until you
  turn it on in Settings → SSTV → Advanced.
- **astar-server's sign-in pages** now come from touchgate 0.1.5, carried in
  astar's own source. A node id in `node.toml` that astar-server can't read now
  stops it at startup with a plain message, instead of a crash.

### Fixed

- **Robot 36 pictures that a link had stretched were not received.** A node
  along the way can lengthen a picture's opening header by about 20 ms, and
  astar then didn't recognise the picture at all. astar now replays such a
  header at its proper timing, so the picture starts and decodes.
- **astar-server's bridge** no longer throws away audio that arrives late in a
  burst after a stall. It now plays that audio a little later, so a short hiccup
  on the link doesn't cut words out.

## 0.1.30-beta — 2026-12-15

Send an SSTV picture from the macOS app, plus newer libraries, a fix for
astar-server's error messages, and a home page that puts the download first.

### Added

- **Send an SSTV picture from the macOS app.** On an AllStarLink
  or EchoLink call you can now send an image of your own. It is hidden until you
  turn it on: Settings → SSTV → Advanced → Show Send Picture. A Send Picture
  button then appears under the call card. Choose or drop an image, pick one of
  eight modes, and the preview shows exactly what will go out and how long your
  transmitter will be keyed, from 42 seconds to over four and a half minutes.
  Stop, or any push-to-talk press, ends it early. A picture longer than your
  transmit time-out can't be sent, and sending never changes the time-out.
  astar-server and the net recorder cannot send pictures.
  See [Sending a picture](https://rcludwick.github.io/astar/macos/sstv/#sending-a-picture).

### Changed

- The [home page](https://rcludwick.github.io/astar/) now starts with the
  **Download for macOS** button, and says which file to pick: `astar.dmg` for
  Apple Silicon Macs, `astar-intel.dmg` for Intel Macs.
- Every library astar uses that could move to a newer version has.

### Fixed

- **astar-server** no longer prints the line of `node.toml` it could not read
  when it reports a mistake in that file. A typo on a `[secrets]` line used to
  put the node password in the log. The message now names the line, the
  column and, where it can, the setting.

## 0.1.29-beta — 2026-12-10

Settings can now test what you typed.

### Added

- **Test your sign-ins.** **AllStarLink** has a **Test** button for each of
  its two sign-ins, WebTransceiver and AppAuth, so you can see which ones work
  for your account without changing the sign-in method. **DMR** has a **Test**
  button for each network's saved password: it logs in with your radio ID,
  logs out again, and says whether the password was right. Neither one places
  a call, and the DMR test needs no dongle. See
  [First run](https://rcludwick.github.io/astar/macos/first-run/#test-your-sign-in)
  and [Setting up DMR](https://rcludwick.github.io/astar/macos/dmr/).

### Changed

- In **Settings → Vocoders**, the System Fusion, NXDN and DMR rows now show a
  green check mark and "Dongle found" while a stick you have added is plugged
  in, and the lock with "Dongle only" otherwise. A plugged-in stick that is
  not on your list does not light them. The explanation under the P25 row is
  gone.

## 0.1.28-beta — 2026-12-08

AllStarLink's new sign-in, and a Bluetooth button that can run the station
without you looking at the screen. **astar now needs macOS 14 or later.** Macs
on macOS 13 stay on 0.1.27-beta.

### Added

- **AppAuth, AllStarLink's new sign-in.** AllStarLink stops issuing the
  WebTransceiver sign-ins astar has used until now on 2027-06-03. astar now
  speaks their replacement, AppAuth, too. It uses the same callsign and
  password, so you have nothing to change: astar asks for a WebTransceiver
  sign-in first and turns to AppAuth if that fails. astar-server does the
  same in the other order, AppAuth first, and `auth` in its `[portal]`
  section changes that. See
  [First run](https://rcludwick.github.io/astar/macos/first-run/#2-enter-your-allstarlink-account).
- **The Pryme PTT-M600 Bluetooth button.** Choose **Pryme PTT-M600** under
  **PTT** in Quick settings' Station card. Its PTT key works like the
  Spacebar: press to transmit, release to stop. None of its other keys can
  transmit.
- **The PTT-M600's extra keys.** Pair the M600 in System Settings and allow
  Input Monitoring when macOS asks. Then **+** and **−** change astar's
  volume. **←/→** picks your next starred favorite, or the previous one if
  you hold it, and astar says its name on its own speaker. Pressing PTT with
  no call up dials that favorite without transmitting; release and press
  again to talk once it answers. While astar runs with the M600 as its PTT,
  those keys don't change the Mac's own volume or control Music. See
  [M600 extra keys](https://rcludwick.github.io/astar/macos/bluetooth-ptt/#m600-extra-keys).

### Changed

- **macOS 14 is the minimum.** This is groundwork for the iPhone and Android
  apps: the Mac app's screens now follow their data through Apple's
  Observation framework, which needs macOS 14, and the level graph and
  spectrum are drawn in a way that can also run on Android. The app should
  look and behave as it did before.
- **A Bluetooth button pressed with no call up says so.** It now reads "Press
  ignored: no call is up. The button works." instead of asking you to release
  the button.
- **Audio configs say Mic Profile.** The picker in Settings → Audio configs
  was labelled just "Profile"; it now matches Quick settings.

### Known problem

- **The sign-in method may not be reachable in Settings.** The choice is
  under **Advanced** in the AllStarLink section, and on macOS 27 that part
  may not open. The default method tries both sign-ins, so you can still
  connect.

## 0.1.27-beta — 2026-11-30

A second Bluetooth PTT button, and a download for Intel Macs.

### Added

- **The Pryme PTT-Z Bluetooth button.** astar now reads the button on a
  Pryme PTT-Z as well as the Inrico B02PTT. Choose **Pryme PTT-Z** under
  **PTT** in Quick settings' Station card. Press to transmit and release
  to stop, just like the Spacebar, and the on-screen button, Space and VOX
  keep working alongside it. The Pryme is only a button, with no
  microphone or speaker, so your audio devices stay as they are. See
  [Bluetooth PTT button](https://rcludwick.github.io/astar/macos/bluetooth-ptt/).
- **An Intel build.** Each release now has `astar-intel.dmg` next to
  `astar.dmg`, the same version built for Intel Macs, signed and notarized
  in the same way. `astar.dmg` remains the one for Apple silicon.
- **`astar-netrec now` serves the recordings page while it records.** With
  `[web] local = true`, a net you record by hand can be watched at
  `http://127.0.0.1:8050/nets/` as it comes in, as it already could under
  `run`. The page closes when `now` finishes.

## 0.1.26-beta — 2026-11-27

Dial an AllStarLink node at an address you choose, for the node that
AllStarLink can't route you to, which is usually your own.

### Added

- **Dial a node at its address: `node@address`.** Normally astar asks
  AllStarLink where a node is and dials the address it gets back. For your
  own node on your home network that address is your router's public one,
  and many routers won't pass a call from inside the network back in
  through it. Now you can type the node number, an `@` and the address you
  can reach it at, such as `55553@192.168.1.50` or
  `55553@mynode.example.com:4570` (port 4569 when you leave it out). The
  recent and any favorite keep the whole string, so redialing goes to the
  same address. Settings → Favorites accepts the same form, and a call
  dialed this way uses the name and talk timer of a favorite saved as the
  plain node number. Thanks to dbalencar for the report and the fix
  ([#2](https://github.com/rcludwick/astar/issues/2),
  [#3](https://github.com/rcludwick/astar/pull/3)).

### Fixed

- **A bare address no longer leaves you guessing why the node hung up.**
  Typing only `192.168.1.50:4569` used to send the address where the node
  number belongs, so a stock AllStarLink node played its "connected to
  node" greeting, failed to find a node named after the address, and hung
  up. A bare address still dials, because an astar-server node accepts it,
  but a caption under the field now says to put the node number first.

## 0.1.25-beta — 2026-11-23

Two new things to listen with: P25 reflectors, in testing, and a monitor
speaker for when astar's output goes to a radio.

### Added

- **P25 reflectors, receive only, in testing.** The P25 rows in the
  reflector directory can now be dialled. Pick one, connect, and you hear
  the talkgroup, with the talker's radio ID on the call card. P25 voice is
  decoded on your Mac by a software IMBE vocoder, so no dongle is needed.
  It is marked **In testing**: it has passed astar's own tests against a
  local P25 parrot but has not yet been heard on a real reflector, so its
  loudness may need adjusting. You can't transmit on P25 yet: the PTT button
  says so on a P25 link. Encrypted calls are never decoded: astar stays
  silent and shows "Encrypted" on the talker line. If a reflector stops
  answering, the card says "P25 link lost" with a Reconnect button. See
  [P25](https://rcludwick.github.io/astar/macos/p25/).
- **Monitor speaker.** If astar's output goes to a USB radio interface, you
  can now also hear the same audio on the Mac's speakers or headphones.
  Pick a device in Quick settings → Speaker → **Monitor**, or in an audio
  config; it has its own volume, and a speaker button in the call controls
  mutes it. Your own microphone is never in it, and if the monitor device
  is unplugged the radio keeps playing. See
  [Hardware](https://rcludwick.github.io/astar/macos/hardware/#monitor-speaker).

### Changed

- **Licensing for the coming phone apps.** `LICENSE-EXCEPTIONS.md` now
  records how the Codec 2 (M17) and D-Star vocoders may ship in app stores,
  under the LGPL conditions Bruce Perens set out, and adds the P25 IMBE
  vocoder (GPL-3.0-or-later) as section 15.

## 0.1.24-beta — 2026-11-20

A quiet release on the outside: the groundwork for sending pictures, and a
cleaner home for the code that repairs pictures you receive.

### Changed

- **Received SSTV pictures are repaired by astar's own copy of the `sstv`
  library.** The step that straightens a picture whose audio arrived with
  gaps or uneven timing used to live inside astar. It now lives in a fork of
  the open-source `sstv` crate, kept in `vendor/sstv` under its MIT licence,
  so the repair can be offered back upstream. Pictures should look the same
  as in 0.1.23-beta.

### Not yet

- **Sending SSTV pictures** now exists in the engine and is proven on the
  test bench, through a stock AllStarLink node and through astar-server, with
  simulated network jitter. It is not in the app or in any shipped build yet:
  a Send Picture button comes later.

## 0.1.23-beta — 2026-11-19

Pictures and video. astar now catches SSTV pictures sent over the air and
keeps them, and the net recorder turns each net into a video it can also
stream live.

### Added

- **SSTV pictures in the macOS app.** When someone sends a slow-scan TV
  picture on an AllStarLink or EchoLink call, astar decodes it and saves it.
  A panel shows "Receiving Scottie 2 · 0:48 of 1:11" while it comes in, then
  the finished picture. **Settings → SSTV** turns it on or off and picks the
  folder (`~/Pictures/astar SSTV` by default), and a gallery window shows
  every picture received. PD, Robot, Martin, Scottie and Wraase modes are
  decoded. astar never sends a picture. M17 and D-Star can't carry one,
  because their voice codecs rebuild speech, not tones. See
  [SSTV pictures](https://rcludwick.github.io/astar/macos/sstv/).

- **Pictures come out clean even when the link drops audio.** Before
  decoding, astar finds every line's sync pulse and puts the line back where
  it belongs, so dropped frames, stuffed silence and a sender's slow clock no
  longer tear or slant the picture. Lines that were lost are rebuilt from
  their neighbours. On a picture sent over AllStarLink, astar also keeps the
  raw packets beside the PNG and rebuilds the audio from them in the sender's
  own timestamp order; whichever decode is better is the one kept.

- **The net recorder saves pictures too.** A picture heard during a recorded
  net is saved in the session's `images/` folder and appears in the
  conversation on the recordings page, at the moment it arrived.
  `astar-netrec sstv <file>` decodes pictures from any WAV, FLAC or packet
  capture.

- **Each recorded net becomes a video.** After a net ends, `astar-netrec`
  draws the whole evening as `video.mp4`: 1080p30 with sound, ready for
  YouTube. The frame shows who is talking and for how long, beside the
  conversation as the recordings page draws it, and the recordings page
  links it. It needs an installed `ffmpeg`. Renders run one at a time and
  never starve the next net. See
  [Video of each net](https://rcludwick.github.io/astar/netrec/#video-of-each-net).

- **Public nets can stream live to YouTube and Twitch.** Switch on
  `youtube_live` or `twitch_live` for a public net and it streams while it is
  recorded, each destination reconnecting on its own if it drops. When the
  machine can't keep up, the stream steps down to 15 frames a second, then to
  720p, and the recording itself never waits on it. Off by default and
  refused on a private net. Stream keys live in `credentials.toml` or the
  environment, and never appear in a log, an error, the state file, or
  `ffmpeg`'s command line or environment. See
  [Going live on YouTube](https://rcludwick.github.io/astar/netrec/#going-live-on-youtube).

### Fixed

- **SSTV pictures heard on the WA7ABU net on 2026-11-18.**
  - Two pictures carried a wide band of wrong colour where the sender went
    quiet and came back half a line out of step; the decoder now finds the
    new step.
  - A short dropout left a coloured bar across a line; it is now rebuilt.
  - Coloured dashes where a single frame was lost are mostly gone.
  - A picture the sender abandoned after a few lines is no longer saved as a
    black rectangle.

### Not yet

SSTV pictures are not drawn in the video or the live stream, and upload to
YouTube and a go-live button on the page come later.

## 0.1.22-beta — 2026-11-14

A release for the node. astar-server now holds a link to an AllStarLink node
the way a stock node does, passes speech through without damaging it, and
keeps a record of every link, so a drop is no longer a mystery.

### Added

- **A link log on the node.** astar-server writes one line when a link
  starts, when the codec is agreed, when the link is up and when it ends. The
  last line says who hung up (us, them or a time-out), the reason given, and
  how long the link lasted. A link that ends within ten seconds of coming up
  also gets a warning line, because that is what a node "dropping off" looks
  like. See
  [Reading the link log](https://rcludwick.github.io/astar/server/#reading-the-link-log).

### Changed

- **The parrot keeps a linked AllStar node connected.** In parrot mode
  astar-server used to hang up after every echo, which suits someone calling
  in for a signal report but made a linked node drop a few seconds after each
  over. A node that links in now stays linked and can talk again. Other
  callers are still hung up after their report.

### Fixed

- **Unfinished calls no longer lock everyone out of the node.** A caller that
  started a call and never finished the opening handshake held one of the
  node's call slots until the server was restarted. On a node open to the
  internet, stray packets could fill every slot, after which every real node
  was turned away as busy. Such a call now ends by itself, and the node no
  longer sets anything up for a caller until that caller has proved its
  address by returning a signed token, the way Asterisk does it. The node
  also used to accept a token it had never issued; it now checks them.

- **Speech passes through the node's bridge undamaged.** The bridge read each
  member's audio once every 20 ms with no slack, so a packet a few
  milliseconds late missed its turn and about half the overs picked up a
  20 ms stall or a 40 ms repeat. Each member now has a small buffer that
  absorbs late packets. It adds about 40 to 60 ms of delay.

- **The parrot plays back what you said, pauses included.** When a node keyed
  by voice level, the parrot dropped the quiet between words, so a five-second
  over came back as under four seconds with the words run together. A late
  packet could also leave a hole in the recording. Both are fixed.

## 0.1.21-beta — 2026-11-13

Bluetooth headsets that work for a whole call, a push-to-talk button you can
hold in your hand, and a directory search that finds AllStar nodes and
EchoLink stations alongside the reflectors.

### Added

- **A Bluetooth push-to-talk button.** The Inrico B02PTT, a Bluetooth
  speaker-mic with a push-to-talk button, keys astar while you hold the
  button, the same as the Space bar. Choose it as the PTT in Quick settings →
  Station, press it once to prove it is yours, and astar finds it by itself
  from then on. It goes through the same transmit time-out as everything
  else, and if the link drops while you are transmitting, astar stops within
  about 2.5 seconds and waits for you to let go before it will key again.
  See
  [Bluetooth PTT](https://rcludwick.github.io/astar/macos/bluetooth-ptt/).

- **AllStar nodes in the directory search.** The search pane has an AllStar
  filter, and All networks includes AllStar nodes as soon as you type. Search
  by node number, callsign, town or frequency. Node numbers now show with
  their callsign and location in recents, favorites and the call header. The
  list ships with the app, so it works on first launch with no network, and
  refreshes itself weekly from hamcall-db.

- **EchoLink stations in the directory search.** While you are logged in to
  EchoLink, the filter in the top right of the search pane offers EchoLink,
  and All networks includes the stations too. If the login drops, the filter
  goes back to All networks, and returns to EchoLink when you log back in.
  See [Searching the reflector directory](https://rcludwick.github.io/astar/macos/reflectors/).

- **Net recordings you can browse.** The net recorder from 0.1.20-beta now
  has pages to go with it: a list of recorded nets, each session's overs
  with a waveform and who spoke, and a player that jumps to any over.
  astar-server serves them under `/nets/` behind sign-in, and
  `astar-netrec` serves them on 127.0.0.1 on the Mac it runs on. See
  [Net recordings](https://rcludwick.github.io/astar/server/nets/).

### Changed

- **VOX ignores clicks.** VOX used to key on the single loudest sample of
  the last few milliseconds, so a tap on the mic, a breath pop or a Bluetooth
  glitch keyed you for the whole hang time. It now listens to how loud the
  mic has been over the last 50 ms and keys only once that has stayed above
  the threshold for 120 ms; nothing shorter than about 70 ms can key it.
  To keep the first word whole, astar sends the 250 ms before VOX keyed
  along with the over. Because loudness reads about 10 dB lower than peaks,
  your threshold is converted once (−40 becomes −50), and the slider now
  stops at −58, because a reading at the very bottom of the meter is
  silence. While VOX is on, the other ways of keying send that 250 ms too.

- **Settings is easier to scan.** Audio configs (renamed from "Saved audio
  configs") and Mic Profiles are at the top, and Transmit folds away like
  every other section.

### Fixed

- **A Bluetooth headset no longer goes silent when the call starts.** Opening
  a Bluetooth headset's microphone switches it into its hands-free mode,
  which changes its sample rate and used to kill the speaker for the rest
  of the call: astar said Connected and you heard nothing. astar now opens
  the mic first and rebuilds a stream whose device changes under it. If a
  rebuild ever fails, the window says "Speaker stopped" instead of staying
  quietly deaf.

- **Turning VOX off no longer forgets its settings.** The threshold and hang
  time went back to their defaults until the next launch.

## 0.1.20-beta — 2026-11-07

A way to capture exactly what a call receives, so a bad moment on the air
can be studied afterwards, and a net recorder that joins a reflector on a
schedule and keeps what it hears.

### Added

- **Packet capture, for chasing audio problems.** Some problems, like the
  hollow echo heard on a long EchoLink call, only show up on the air and are
  gone by the time you reconnect. Packet capture keeps the evidence. Turn on
  **Debug mode** in **Settings → Recording → Advanced**, and a capture button
  with a ladybug appears next to Record (⇧⌘R). Press it during a call and
  astar writes every packet that call receives to a `.pcap` file, which
  Wireshark opens, with a small `.jitter.jsonl` file beside it recording how
  late each packet arrived. Press it again, or hang up, and it stops. The
  packets are saved as they arrived, after any decryption, and they are
  written on their own thread, so a capture can't disturb what you hear.
  The folder keeps itself under a size limit you choose, deleting the oldest
  files first. These files hold other people's voices, so keep them to
  yourself. See
  [Packet capture](https://rcludwick.github.io/astar/macos/packet-log/).

- **The node can capture packets too.** astar-server has the same switch
  (`[packet_log] debug_mode` in `node.toml`, or Debug mode on its Settings
  page) and a capture button on its Recordings page, where the captures can
  also be downloaded. See
  [Packet capture on the node](https://rcludwick.github.io/astar/server/packet-log/).

- **A net recorder.** `astar-netrec` is a small receive-only program for a
  Linux machine or a Mac. You list your nets (which M17 or D-Star reflector,
  which day, what time) and shortly before each one it joins, records the
  whole evening plus one file per over, logs who talked when, and leaves. It
  has no microphone or push-to-talk line, and three separate layers keep it
  from ever keying. It is built from source for now. See
  [Net recorder](https://rcludwick.github.io/astar/netrec/).

### Changed

- **The Account section of Settings is now called AllStarLink,** which is
  what it holds: your callsign, node number and allstarlink.org password.

### Fixed

- **Settings → Recording → Advanced opens.** Clicking it turned the
  triangle, but nothing appeared below it, because the whole group sat
  inside one row of the Settings list and the row never grew. Each setting
  under it is now a row of its own.

## 0.1.19-beta — 2026-11-04

EchoLink that stays in time on a busy conference, a built-in D-Star vocoder,
recordings without a beat, and a Settings pane you can fold.

### Added

- **D-Star can run without a vocoder stick.** astar now has a built-in
  software vocoder for D-Star: Bruce Perens' AMBE 3600×2400 implementation.
  Choose it in **Settings → Vocoders**, or with `[vocoder] dstar =
  "software"` in `node.toml`; the dongle stays the default, and nothing
  switches by itself. With no stick added, the Vocoders section and a
  refused D-Star connect offer it in one click. It is D-Star only: System
  Fusion, NXDN and DMR still need a dongle, because their AMBE+2 codec is
  patented until 2028-05-20. The vocoder is LGPL-3.0; see
  `LICENSE-EXCEPTIONS.md` §9. See
  [Vocoders](https://rcludwick.github.io/astar/macos/vocoders/).

- **Settings folds.** Every Settings section sits behind a disclosure
  triangle, with **Expand All / Collapse All** beside the title and
  Option-click to open or fold them all. astar remembers which sections you
  left open; a fresh install opens just Operator and Account. Buttons that
  jump to a section, such as "Open Vocoder Settings…", open it on the way.

- **The node warns that an M17 reflector it monitors goes out on your
  links.** The monitor never sends voice to the reflector, but what it hears
  is relayed to every AllStar node and EchoLink station on the node, and a
  linked radio transmits it. The admin page, the settings page's M17 card,
  the `POST /m17` reply (`relays_to`, `warning`), `/status` (`m17_relay`),
  Discord's `/dial m17` reply and the log all say so, with how many stations
  are connected at that moment. The 0.1.17-beta notes and the Discord page
  understated this and are corrected.

### Fixed

- **EchoLink calls no longer fall further and further behind** on a busy
  conference or repeater that never pauses, which could leave the audio
  sounding hollow. Received EchoLink audio now plays through the same
  adaptive jitter buffer as AllStarLink (the **Jitter buffer** switch and
  its Min/Max apply), and the call-quality line under the meters now shows
  on EchoLink calls too.

- **The jitter buffer gives back an over-deep cushion and recovers after a
  stall,** on AllStarLink as well as EchoLink. It now drops the odd frame to
  shrink while audio keeps arriving, as Asterisk's does, and after a network
  stall it skips the frames that are badly overdue instead of staying behind
  for the rest of the call.

- **Recordings no longer have a regular beat.** An app recording of an
  EchoLink call could carry a flutter about once a second: the recorder
  wrote short stretches of silence the speaker never played, then dropped
  audio to catch up. Recordings of M17, D-Star, DMR, YSF and NXDN calls on a
  44.1 or 48 kHz output had the same flaw.

- **`dstar-listen` and the other listen tools build again** with the
  software vocoder in, and the YSF, NXDN and DMR listen tools build on their
  own.

## 0.1.18-beta — 2026-11-01

Favorites shared across every network, EchoLink on the same dial row as the
rest, an EchoLink section in Settings, sharp station text and even call
buttons.

**Updating from 0.1.16-beta?** 0.1.17-beta wasn't released on its own, so its
notes apply to this update too (see the full changelog): EchoLink, recording, and the server's
public page, sign-in and Discord bridge. One of them needs you to do something.
If you use D-Star, System Fusion, NXDN or DMR, add your DVstick or ThumbDV
once in **Settings → Vocoders**, because astar now opens only the vocoder
sticks you've added.

### Added

- **Favorites shared across every network, and EchoLink on the same dial
  row.** The saved-nodes menu beside the dial field now lists favorites and
  recents from every network, whichever one is selected, each marked with its
  network: pick a DMR talkgroup while on AllStar and the picker switches to
  DMR with the network, talkgroup and timeslot filled in, ready for
  **Connect**. Saved nodes are keyed by network and target, so EchoLink node
  1234 and AllStar node 1234 are separate favorites, and Settings → Favorites
  lists them all with a network tag. EchoLink no longer swaps the dial row
  for a form of its own: type a callsign or node number in the same field,
  or click the magnifying glass to browse the station list in its own pane
  and choose a station into the field. One line under the row logs in or out
  with what Settings → EchoLink saved, or points you there. Stars in the
  station browser, on the dial row and on a call are the same favorite, and
  the browser's **Favorites** filter shows them with their live free/busy
  dot, still listing the ones that aren't online right now. They travel in
  an exported config with the node directory.

- **Settings → EchoLink.** The EchoLink callsign, password and **Log in
  automatically** now have a section in Settings, beside the AllStarLink
  account: the one place they are edited now that the dial card has no login
  form. The eye button in the password field shows the saved
  password. The section also holds the location text other stations see
  beside your callsign, which had no control before, plus Log in / Log out
  and a Clear that asks first. None of it goes into an exported
  `.astarconfig`.

### Fixed

- **The EchoLink station list's text was blurry.** Switching the network to
  EchoLink slid the station list in from the top. The list is an AppKit table,
  and the slide left its scroll position on a fraction of a pixel, so every
  row's text sat between pixels and came out soft, most visibly on a non-Retina
  (1x) display. The list now fades in instead, and lands on whole pixels.
- **The call controls are one height.** Hold to Talk and Record grew from
  their text and symbol and stood 35 pt tall, while Disconnect, whose phone
  symbol is short, stood 28 pt. All of them, including the VOX, listen-only and
  receive-only blocks that take the push-to-talk button's place, now share
  Disconnect's 28 pt, and the recording clock no longer changes it.

## 0.1.17-beta — 2026-11-01

EchoLink, recording, and a safety fix for D-Star. On the server side, the node
gets a public page, sign-in, a settings page and a Discord bridge.

### Before you update: add your vocoder stick

If you use D-Star, System Fusion, NXDN or DMR, astar will not open your
DVstick or ThumbDV after this update until you add it once in
**Settings → Vocoders**. Until you do, those networks stay out of the picker.
The call card offers an **Add Vocoder…** button while a stick is plugged in,
and adding one takes a few seconds. The section on vocoder trust below says
why. See [Vocoders](https://rcludwick.github.io/astar/macos/vocoders/).

### Added

- **EchoLink.** EchoLink is a new segment in the network picker. Sign in with
  your validated callsign and EchoLink password, and the station list
  appears where the dial field usually is. You can filter it, search it and
  refresh it, and a dot beside each station shows whether it is free or busy.
  Then pick a station to call it, and talk with the usual push to talk. Chat
  works both ways. astar never signs in by itself unless you tick **Log in
  automatically**, and even then it never calls anyone. EchoLink stops
  transmitting after 10 minutes of continuous talk, and the talk timer warns
  you before that. Calls are outgoing only for now. The audio is GSM 06.10,
  in a pure-Rust codec that decodes the standard's official test vectors bit
  for bit. See [EchoLink](https://rcludwick.github.io/astar/macos/echolink/).

- **A Record button.** It sits beside the talk control, and **⌘R** does the
  same. While it records, the button turns red with a running clock, and a
  red dot appears on the menu-bar asterisk. Each recording is a FLAC file in
  `~/Music/astar Recordings`, named for the time, network and node. The
  default **Stereo** layout puts the other station in your left ear and your
  own transmit in your right, and two more layouts are offered. **Always
  record** starts a recording on every connect. Quitting astar mid-recording
  finishes the file properly. See
  [Recording](https://rcludwick.github.io/astar/macos/recording/).

- **GSM on AllStarLink links.** astar now accepts GSM 06.10 calls from nodes
  that offer nothing else.

- **astar-server can join EchoLink.** With an `[echolink]` section and your
  `-L` callsign, the node signs in to EchoLink, and you dial EchoLink
  stations from its admin page. It stops sending the net to a station after
  10 minutes without a pause. See
  [astar-server → EchoLink](https://rcludwick.github.io/astar/server/echolink/).

- **astar-server can record every transmission.** With `[recording] enabled
  = true`, each over on any link becomes its own FLAC file. The admin page
  plays, downloads and deletes them, and **Download all** packs them into
  one `.tar` for [unamblify](https://github.com/rcludwick/unamblify), with
  the M17 codec frames alongside. Size and age limits keep the folder from
  growing without end. See
  [astar-server → Recording](https://rcludwick.github.io/astar/server/recording/).

- **A public page for the node.** Set `[web] public_bind` and the node
  serves a read-only page on its own listener: what it is linked to, who is
  talking, today's activity, a live spectrum and a level graph. If you turn
  it on, the net's audio streams live too, as Opus to the page and as
  `/stream.mp3` for anything that plays internet radio. The node gets its
  own Let's Encrypt certificate. It can also keep a DNS name pointed at
  itself, through Porkbun, Cloudflare, deSEC, Hetzner, DigitalOcean, Linode,
  Gandi, Vultr, IONOS, bunny.net or Gcore. Nothing on the page can change
  the node. See [The public page](https://rcludwick.github.io/astar/server/listening/).

- **Signing in to the node's admin pages from anywhere.** People sign in
  with a passkey, a security key or an authenticator app. There are no
  passwords. Admins need a passkey or a security key. An authenticator app
  signs in viewers only. Accounts come from invites, and a risky action asks
  you to confirm it's you again. From the node itself, `curl` and the
  `astar-server admin` command keep working without signing in. See
  [Signing in](https://rcludwick.github.io/astar/server/admin/).

- **A settings page for the node.** `/settings` edits every section of
  `node.toml` in place, and comments and hand edits survive. Each section
  has its own card with its own **Save**, and every field says whether it
  applies live or waits for a restart. **Restart node** restarts the daemon
  in place, and asks first while the node is on a net. The page also holds
  the credentials, in a `credentials.toml` beside `node.toml` that only its
  owner can read.

- **A Discord voice channel can listen to the node.** The bridge joins the
  node's conference as a listen-only member: the channel hears the net, and
  the net never hears the channel. No setting can change that. Slash
  commands let people in the channel link the node to an AllStar node or an
  M17 reflector, ask what it is linked to, and take turns holding a shared
  mic for the channel. Approvals have four tiers, and the bridge has its own
  admin page. See [Discord bridge](https://rcludwick.github.io/astar/server/discord/).

- **The node can monitor an M17 reflector, receive-only.** Dial one module
  from Discord or `POST /m17`, and whoever talks there is heard on the
  node's conference. The node sends the reflector only what it takes to
  hold the link open, so it never transmits toward the reflector. What it
  hears is relayed to the node's AllStar links and EchoLink stations,
  though, and a linked node with a radio transmits it. It's off until
  `node.toml` has an `[m17]` section, and the settings page edits that
  section.

- **astar-server ships as one static executable.** It's a single file per
  architecture, with the public page, the streams, sign-in, Discord and DNS
  all built in. Codec 2 and LAME are compiled into it, and their source is
  in this repository (see `LICENSE-EXCEPTIONS.md`).

### Changed

- **astar opens only the vocoder sticks you have added.** A vocoder stick
  and many radio CAT/PTT cables use the same FTDI USB chip, and nothing on
  the USB side tells them apart. Earlier builds found a stick by opening
  every port with that chip's id. Opening a port raises its DTR and RTS
  lines, so a D-Star connect could briefly key a radio plugged into such a
  cable. Now astar opens a port only when its USB serial number is on your
  list in **Settings → Vocoders**, and holds DTR and RTS low from the moment
  it opens. Adding a stick warns you about cables first, then checks that
  the device answers as a vocoder. A DVstick 33 is recognised but can't be
  added yet. The list is never exported in a `.astarconfig`. astar-server
  has the same rule, with `[vocoder] trusted_serials` and
  `astar-server vocoder add`.

- **The node's web pages run on astar's own HTTP server**, which reads each
  request strictly and puts the same security headers on every answer. A
  chunked upload to the control port is now refused with
  `411 Length Required`. `curl -d` sends a `Content-Length` and isn't
  affected.

- **The control port refuses a request that names a foreign host**, on
  every route, and caps request bodies at 64 KiB. This blocks a web page that
  tries to reach the port by pointing its own DNS name at your machine.

- **The node's pages follow the system appearance**, with a light theme
  alongside the dark one.

### Fixed

- **The call-quality line said "buffer 0 ms" on a healthy call.** It was
  showing the wrong figure. It now shows how much audio the jitter buffer
  is actually holding.

- **AllStarLink links to stock nodes were unreliable.** A new test bench
  links astar-server to a real AllStarLink 3 node in containers, and it
  found several problems, which are fixed:
  - a link from a ClearNode dropped after a second or two (fixed on the
    bench, not yet confirmed against a real ClearNode on the air);
  - registration could flood the server after a restart;
  - a link that never finished the key handshake was heard all the time;
  - links didn't say goodbye the way `app_rpt` expects.

- **The Discord bridge never delivered any audio.** The decoder it needs
  wasn't compiled in, so the channel stayed silent while reporting itself
  healthy. Now it works, and a feed that stops is reported in the channel
  and on the admin page.

## 0.1.16-beta — 2026-09-15

The macOS 27 release: the main window laid out again, and the frosted look
reaches the top edge.

### Changed

- **The title bar is part of the frosted window.** The blurred material now
  runs from the top edge down, with the traffic lights and title sitting on
  it, instead of a separate strip above the content.

- **The network picker folds instead of clipping.** Regular where it fits,
  small where that fits, and a popup menu below that — every network stays
  reachable at every window width. A fresh call window opens at 470 pt,
  wide enough for the full control on macOS 27; a window you have already
  sized stays the size you left it.

- **The Discord invite is on the front page and in the site's title bar**,
  and the README no longer carries version numbers that can go stale.

### Fixed

- **The title bar was completely transparent on macOS 27.** A titled window
  with a clear background gets no title bar backdrop at all on 27 — the
  traffic lights and title floated on the bare desktop. The window keeps its
  stock background now; the blur never needed a clear one.

- **The window's minimum width cut both edges off every row on macOS 27.**
  Its roomier segmented controls pushed the six-network picker past the
  310 pt minimum, and the scrolling pane centred and clipped the overflow.
  See the folding picker above.

- **The jitter buffer sliders drew a dotted smear in a narrow window.** Those
  were tick marks, seventeen per slider. The sliders still land on 10 ms
  steps; they just no longer draw them.

## 0.1.15-beta — 2026-09-12

Received AllStarLink audio gets a jitter buffer, and the "+" that adds a
config or a mic profile is one visible button everywhere it belongs.

### Added

- **The jitter buffer is a setting, on both clients.** Quick settings →
  Speaker gains a **Jitter buffer** switch and the depth window it may adapt
  between — **Min** (40 ms) and **Max** (200 ms), Asterisk's own numbers. On
  by default, live mid-call, saved and exported with the rest of the audio
  settings. No config-version bump: a reader that predates the keys reads the
  defaults.

- **A call-quality line under the meters.** On AllStarLink:
  `jitter 12 ms · buffer 60 ms · lost 0 · late 0`, with `· underruns N`
  appended only when there are some — that one is the alarm, not a statistic.
  Those figures are in the snapshot, the C header and both bindings too.

### Changed

- **Adding a saved config is one obvious button, and the new config is
  there.** The label wedged above the list is now a **+** on the Saved configs
  header. The config it makes arrives expanded, scrolled into view, with its
  name selected so you type over it — and the config you are running stays
  the one you are running.

- **A + starts a new mic profile everywhere one can start.** Mic Profiles,
  Quick settings' mic row, a saved config's mic row and the analyzer's own
  header all carry it, and it opens a blank sheet with the keyboard already
  in the name field. "Open Mic Analyzer…" and both "Analyze…" links are gone:
  three names for one action.

### Fixed

- **AllStarLink audio no longer stutters when the network does.** Received
  voice went straight from the wire to the speaker, so a packet more than
  about 10 ms late played as a hole and a call that started choppy stayed
  choppy. The receive path now runs an adaptive buffer on the playback clock,
  absorbing late and reordered packets and interpolating the odd lost one.
  Off by a switch if you want the old path.

## 0.1.14-beta — 2026-09-10

One fix, reported on GitHub the day the public repo opened.

### Fixed

- **The Keychain items are filed under `com.astar.app`, not the author's
  callsign.** Keychain Access shows a password item by its service name, and
  astar's was `com.aj7hr.astar` — so what a new user saw first was somebody
  else's callsign. Both items, the AllStarLink account and the DMR passwords,
  now live under `com.astar.app`. Anything saved under the old name is moved
  on the next launch and the old item removed; nobody re-enters a password.
  (Fixes [#1](https://github.com/rcludwick/astar/issues/1).)

- **The unit tests no longer touch the login Keychain.** One test built a real
  session through the live factory and read the Keychain on every run, which
  raised a password prompt — and parked the whole suite when the screen was
  locked. It uses in-memory stores now.

## 0.1.13-beta — 2026-09-09

A microphone-setup release, mostly. The analyzer is a pane of the main window
rather than a window of its own, it opens on the microphone your profile
actually uses, and its threshold is now a level you can read straight off the
canvas instead of an estimate drawn a few dB too high. Last heard grew from one
name into a short history, the mic gains reach as far as the speaker's, and the
AllStarLink account asks for nothing but a password.

### Added

- **Last heard is a history: the three most recent stations, each with its
  age.** M17, D-Star and System Fusion all keep one, and both clients show it —
  the macOS popover and the Iced client's status card. A single name answers
  "who is talking"; three with ages answer "who is on this net", which is the
  question you actually have when you join one. AllStarLink stays blank on
  purpose: a node number is who you dialled, not who is speaking.

- **The mic analyzer is a pane of the main window, not a second window.** It
  opens in place, scrolls when the window is short, and Back returns to the
  pane that sent you there — from Quick Config or from a Setup — rather than
  leaving you to find your way home.

- **Analyze says what it found before you save it.** One line under the button
  gives the broadband noise floor it measured and the frequencies it would
  notch — or that nothing cleared the threshold at all — so the profile you
  write is one you have already read.

### Changed

- **The analyzer's threshold is an absolute level in dBFS, and the background
  noise has a line of its own.** The slider used to read "Noise floor +N dB"
  and the dashed line was tagged "(est.)" because it genuinely was one: it came
  from the coarse display spectrum while the detector medianed a finer FFT, so
  it sat several dB high and notches landed visibly beneath it. The slider is
  now a threshold in dBFS (-100 to -20, default -60) drawn on the canvas's own
  axis, and the background line is drawn and labelled separately. Nothing is
  estimated any more: a peak above the orange line is a peak Analyze notches.

- **A microphone with nothing above the threshold saves as a pass-through
  profile.** A clean mic used to come back with notches invented out of its
  noise floor. Now the profile records that there was nothing to remove, and
  says so.

- **Mic Level and TX Gain reach 400%, matching the speaker.** Both were
  clamped at 200% on the mic lane — the capture gain and the final TX trim
  after the compressor — while the speaker side already had 400% of headroom
  for lifting a quiet station on a mixed net. A quiet mic, or a hot one that
  still wants more reach after compression, is the same case. The per-Setup
  "Vol" slider was left behind by that earlier change and now matches the main
  one at 100-400%.

- **For maintainers: a release is `just release <version>`.** One command bumps
  the version in all five of its homes, refreshes the bundled reflector
  snapshot, runs every gate and builds the signed, notarized DMG. Publishing is
  a separate, deliberate second step — `just publish`. See `docs/RELEASING.md`.

### Fixed

- **The mic analyzer opens on the microphone the profile is using, and
  switching devices actually switches.** This is what "the UCI150 shows
  silence" was: the analyzer always monitored the system default, so a profile
  built for a USB radio interface was measured from the built-in mic — and
  picking the right device in the analyzer changed the label without changing
  the audio, because the engine treated a monitor that was already running as
  nothing to do. It now switches when the device differs, stays idempotent when
  it does not, and a switch that fails keeps the old device rather than
  half-forgetting it.

- **The AllStarLink account asks for a password only, and the token comes
  from AllStarLink's API.** astar now mints the WebTransceiver token through
  the documented `auth-wt-legacy` endpoint with your callsign and account
  password; no node number is involved, and the field is gone from Settings
  for good. (0.1.12-beta had dropped it while still scraping the portal page,
  which does need a node, so the Test button read "rejected"; the field came
  back for a day and left again once the API path shipped.) The engine keeps
  the page scrape as a fallback for configs that still carry a node.

## 0.1.12-beta — 2026-09-07

A System Fusion release, mostly. Your over now carries your callsign, so the
reflector and the radios on it know who is talking; the transmitted audio is
no longer scrambled on the way out; last heard names the talker on every
digital network; and the AllStarLink account asks for one thing less.

### Added

- **Last heard: the popover names whoever keyed up on M17 and System Fusion,
  as it already did on D-Star.** M17 carries the source callsign in every
  stream and astar used to throw it away; System Fusion's was decoded all
  along with nothing to display it. One line now answers for whichever
  digital network is live. AllStarLink stays blank on purpose: a node number
  is who you dialled, not who is speaking.

- **A System Fusion over says who is transmitting.** An over opens with a
  real header frame at key-down, weaves your callsign through the data
  channel beside the voice, and ends with a terminator that carries the
  callsigns rather than five frames of silence. Before this the data channel
  went out zeroed, and a reflector dashboard showed the over with nobody's
  name on it.

### Changed

- **The AllStarLink account asks for a password, not a node number.** The
  portal mints a WebTransceiver token without one, so the node field was a
  hoop. The engine now sends the node only when a config carries one, and a
  node saved by an earlier build is kept, unused, rather than deleted.

- **The Python binding can no longer drift from the C ABI.** Its struct
  mirrors are checked against the generated header in CI, the way the
  header itself is checked against the Rust.

### Fixed

- **System Fusion transmit was permuted twice.** The decode path has always
  mapped a received frame from the codec's bit order to the chip's; the
  encode path wrapped the chip's bytes as if they were already in codec
  order, so every transmitted frame was permuted a second time and 1 bit in
  49 landed where a receiver expected it. Receive was clean, and so was
  D-Star, which has no permutation. Pinned bit for bit in a test and by a
  tone loopback on the dongle.

## 0.1.11-beta — 2026-09-07

System Fusion is the third digital network astar speaks: link a reflector,
hear it, and key back into it with a ThumbDV. The node daemon now runs
wideband by default, refuses a peer it cannot decode instead of failing
silently, and finally writes a log. And every digital network shares one
audio lane, so the meters, the spectrum and your microphone settings mean
the same thing whichever network is live.

### Added

- **System Fusion (YSF): link a reflector, hear it, and transmit**, with the
  ThumbDV in DN mode. YSF sits beside AllStarLink, M17 and D-Star in the
  network switcher and gets everything the others get — its own audio
  profile, level meters, spectrum, last-heard, a timeline that records your
  own overs, and a live link that reports as connected rather than looking
  like a failed one.

  One dongle means one direction at a time. While you are keyed, received
  voice is not decoded — there is a single AMBE-3000 behind the ThumbDV, and
  D-Star has always made the same trade. Callsigns cost no vocoder, so
  last-heard stays truthful while you talk; a busy reflector simply goes
  quiet for the length of your over.

  **Receive is verified on live reflectors; transmit so far only against a
  parrot on the bench.** D-Star and M17 transmit are the ones verified on
  live reflectors.

- **`ysf-listen` and `ysf-parrot`, for the bench.** `just ysf-listen
  <host> <callsign>` links a reflector and plays it — or captures it with
  `--wav` — which is the hardware checkpoint in one command. `just
  ysf-parrot <port>` runs a System Fusion parrot on your own machine, the
  twin of `just m17-parrot`: key into it from astar and hear yourself, with
  nothing on the air. Frames are relayed verbatim, so it hides no framing
  bug.

- **DMR in the bundled reflector directory.** The 2026-09-07 snapshot
  carries 3,415 reflectors across seven networks, now including hamcall-db's
  DMR masters — 185 servers, named and counted. astar has no DMR client yet,
  so they are listed rather than dialable.

- **The node daemon has a voice.** `astar-server` depended on `tracing` and
  never installed a subscriber, so 35 log sites in the engine dispatched to
  nothing and a hub could run for days emitting one line. It now installs
  one — `info` by default, `RUST_LOG` overrides, timestamps and no ANSI
  because this lands in journald — and codec negotiation prints a line per
  inbound call naming the caller, what it can carry, what it asked for and
  what was accepted.

### Changed

- **astar-server prefers signed 16-bit linear by default** and rejects a peer
  with no usable codec instead of accepting one it cannot decode; µ-law-only
  nodes are still accepted, and the reject carries Asterisk's own CAUSE and
  CAUSECODE. In the other direction, a peer that answers with a format the
  station never offered is hung up on rather than transmitted to: a `ulaw_only`
  node no longer ends up sending wideband because the far end asked for it.

- **One audio lane**: M17, D-Star and System Fusion now share the station's
  single audio router; level meters and spectrum are computed once at the
  microphone and the speaker for every network.

- **The docs say a licence is required before first contact.** The page
  someone follows from download to first QSO listed a Mac, an account and a
  headset and stopped there, while every step on it ends with a real
  transmitter keying on a real band. The DVstick 30 is also documented as
  known-working rather than buy-at-your-own-risk: it enumerates as the same
  FT230X the dongle scan looks for, and it is what astar is developed
  against day to day.

### Fixed

- **The beat on System Fusion receive.** YSF delivers five 20 ms frames at
  once every 100 ms, and handing each burst straight to the output bus left
  it starved for the remaining 60 — roughly two audible gaps a second, worse
  the longer somebody talked. Decoded audio is now released one frame per
  20 ms behind a small cushion, the same arrangement D-Star uses, at the same
  cost of about 60 ms of latency.

- **Garbled System Fusion transmit.** The encoder dropped every microphone
  frame past the fourth in a pass, which is dropped speech, and the last
  frames of an over were lost or arrived during the *next* one as somebody
  else's audio. Captured frames are now queued the way received ones already
  were, and the encoder is drained before the over closes.

- **A rejected inbound call — bad CALLTOKEN, failed auth, or no common codec —
  no longer leaves a call number and a `max_calls` slot held forever.**

- **The app dials as a slin16 station again whichever network it used first.**
  Digital voice now rides a 16 kHz station through an exact 8↔16 kHz bridge
  instead of pinning the engine to 8 kHz.

- **A node that answers calls keeps its own codec policy.** Turning the
  inbound listener on pinned the station to µ-law at 8 kHz whatever it had
  been configured for, and on an engine already running at 16 kHz the
  mismatch meant the node answered nothing at all.

- **A stated FORMAT is honoured as a request, not treated as a hint.** A node
  that lists 16-bit linear for completeness but asks for µ-law was answered
  with slin16 and dropped the call silently — the worst shape a negotiation
  failure can take. Nor is a wideband codec asserted over a peer that sent no
  CAPABILITY at all: its stated format is the only thing it actually told us.

- **Registration fails over between a registrar's addresses.** A registrar
  hostname is commonly several hosts and they do not all answer a given
  source address, so pinning one is a bet that gets re-lost whenever the far
  end changes — silently, with REGREQs going out forever and nothing coming
  back. The retry ladder now advances one candidate per attempt and stays on
  whichever address answered.

- **VOX pre-roll and speech onset are no longer lost on D-Star/YSF key-down**,
  and YSF key-ups now appear in the timeline.

- **A live D-Star or System Fusion session draws its spectrum.** The graphs
  dispatched to AllStarLink and M17 only, so the two dongle networks showed
  empty bars.

- The self-hosted M17 parrot (`just m17-parrot`) replays at exactly 40 ms per
  packet; it drifted 4 % slow and was audible as a beat after a few seconds.

## 0.1.10-beta — 2026-08-30

Noise reduction that works while you are talking — new, and off until you turn
it on. Plus failures that say what went wrong, and every dependency brought
current.

### Added

- **Noise reduction that can clean up under your voice.** astar's noise
  reduction has always been a gate: it quietens the gaps between words, and by
  its nature can do nothing about a fan, traffic or a noisy room while you are
  actually speaking. There is now a second option that can — a small neural
  network (RNNoise, via the pure-Rust `nnnoiseless`) running on the microphone
  at the device's own rate, before anything else touches it.

  **It is off by default, and it has not been judged on real air yet.** Tick
  "Noise reduction" in Settings to try it. Whether it helps on your microphone
  — and especially whether it survives a low-bitrate vocoder like Codec 2 or
  AMBE, which allocate bits by spectral structure and may not thank you for it
  — is an open question this release does not answer. That is why the default
  is off, and why it stays off until somebody has sat and listened.

  It needs a capture device running at 48 kHz, which most USB radio interfaces
  are. A device that cannot offer 48 kHz keeps the old hum filter and gate
  instead of being fed audio the network was never trained on, and a line
  underneath the toggle tells you which of the two is running — or which
  *would* run, when you are not in a call and there is nothing to measure.

  A **Strength** slider appears alongside it, from full down to bypass. Turning
  it down leaves more of your original audio in the mix, which is the dial to
  reach for if it sounds over-processed.

  The hum filter stays in the chain either way: a measured notch removes a
  cheap microphone's whine deterministically, and a general-purpose network has
  no particular reason to treat a steady in-band tone as noise. The gate stands
  down only while the network is running, and comes back the moment it is not.

  The cost is about 35.7 µs of CPU per 10 ms of audio — 0.357% of one core,
  measured on Apple silicon and not yet anywhere else — and up to roughly 20 ms
  of extra delay on transmit, which is under one voice frame and does not delay
  keying. The design, including what has and has not been measured, is written
  up in `docs/design/noise-suppression.md`.

  There is also an `ASTAR_MIC_DENOISE` environment variable (`neural`,
  `legacy`, or `off`) for anyone who wants to A/B the two chains directly. It
  chooses which chain the checkbox turns on; it does not turn anything on by
  itself.

- **A published release list**, at
  [`/api/v1/releases.json`](https://rcludwick.github.io/astar/api/v1/releases.json),
  built with the docs from the app's own `MARKETING_VERSION` so it cannot
  describe a version that was never built. Every release carries both the
  display `version` and a strict-SemVer `semver`, so a client written against
  either one keeps working across the spelling change below.

- **A Discord server**, linked from the site header, the front page and the
  README.

### Changed

- **Versions are real SemVer from here on**, this one included, and the app and
  the Rust workspace now spell a release identically — they had been carrying
  two different strings for the same version because Cargo demands the hyphen.
  `just ci` fails if any of the five places that record a version disagree.
  Released versions are not retrofitted.

- **astar asks capture devices for 48 kHz.** It used to take whatever a device
  called its default. 48 kHz is what the new noise reduction requires, and it
  is the better rate regardless: 48 → 8 kHz is a clean 6:1 decimation where
  44.1 → 8 kHz is 5.5125:1. A device that does not offer it keeps its own
  default and simply does not get the neural chain.

- **Every dependency a major version behind was brought forward**: cpal
  0.15 → 0.18, rubato 0.16 → 5.0, rand 0.8 → 0.10, base64 0.22 → 0.23,
  libloading 0.8 → 0.9, md-5 0.10 → 0.11, and toml 0.8 → 1.1 in the Iced
  client, alongside 52 packages moved to their latest compatible versions.
  Device names are unchanged across the cpal upgrade, so saved input and
  output selections still resolve; cpal 0.18 also finds output devices 0.15
  did not enumerate.

### Fixed

- **Failures say what actually went wrong.** A dial that failed used to read
  something like "astarstation error -7: audio error" — a number and a
  category, neither of which tells you what to do about it. The engine knew
  more all along and had nowhere to put it; now it does. D-Star failures name
  the real reason instead of listing the three likeliest causes, and everything
  else shows the engine's own sentence rather than an error code.

  A microphone or speaker that will not open is the deliberate exception: it
  says simply "Couldn't open audio device, is it busy or unplugged?", because
  every cause behind that code has the same two remedies and naming which one
  it was would give you nothing more to act on.

  Failures are also **orange** now rather than red, matching every other
  warning in the app. A dial that did not go through is something for you to
  fix, not a fault in astar.

- **Switching networks clears the dial field.** A node number typed for
  AllStar is not an M17 or D-Star target and never was, but it used to stay
  in the box after the switch, looking like one. Picking a favorite, a recent
  or a reflector still fills the field as before — those set the target and
  the network together.

- **Two security advisories** in the WireGuard transport's dependencies,
  both inherited from boringtun 0.6: a timing-variability finding in
  curve25519-dalek (RUSTSEC-2024-0344) and a panic in ring's AES with
  overflow checks on (RUSTSEC-2025-0009). boringtun 0.7 clears both, and
  the dependency audit is now clean.

- **The docs site republishes on a changelog-only edit.** Its path filter
  never matched `CHANGELOG.md` — the file the site renders is a symlink to
  it — so a release that touched nothing else would not have rebuilt the
  page announcing it.

## 0.1.9beta — 2026-08-29

Who you are, at the top of Settings — and the first bricks of DMR.

### Added

- **The start of DMR: `crates/astar-dmr`.** DMR is not one network — it is a
  family of independently run ones that share a protocol, and a talkgroup
  number names nothing on its own (TG 91 exists on several of them and is a
  different room on each). So the first thing built is the address, not the
  wire: TGIF, FreeDMR, DMR+, SystemX, AmComm, VKDMR, FreeSTAR and ADN are
  grouped together as "Independent networks", and BrandMeister stands apart
  behind a consent gate that is shut until the operator opens it. Nothing
  dials DMR yet.

- **A DMR radio ID field**, in its own section below the AllStarLink account.
  DMR does not put a callsign on the air — it addresses radios by a number
  registered at radioid.net against a verified licence. That is a different
  credential from a callsign, so it gets its own field rather than being
  bolted onto one that means something else. Exported configs carry it under
  the same "Callsign and radio ID" checkbox, so a file you hand to someone
  else still leaves your identity behind. Nothing dials DMR yet, and the
  field says so.

### Changed

- **Settings fields have standing labels.** Callsign, DMR Radio ID, Node number
  and Password each carry a label in their own column instead of relying on
  placeholder text. A placeholder is not a label: it disappears exactly when
  the field has content, which is the moment you most want to know what you are
  looking at. The Operator and Account sections share one label width, so the
  pane reads as one form rather than two stacked by accident. The password
  keeps a placeholder for the one thing a label cannot say — "Re-enter to
  change", because an empty box there means unchanged, not blank.

- **Your callsign is the first thing in Settings.** It used to sit at the
  bottom of the AllStarLink account panel under an "M17" heading, which said
  two wrong things at once: that it belonged to M17, and that it was part of an
  AllStarLink account. It is neither. M17 sends it in every frame, D-Star puts
  it in every header, YSF carries it in every data packet — and AllStarLink is
  the one network that never transmits it, because there you dial as a node
  number. It is now an "Operator" section above everything else, and the
  AllStarLink account panel below it **no longer has a callsign box at all.** Your allstarlink.org login *is* your callsign;
  a second field for the same fact was only ever a way to get the two out of
  step. The account panel says which callsign it signs in as, and changing it
  above updates the saved account without asking anyone to retype a password.
  Clearing the account leaves your callsign alone — that is who you are, not
  an account detail.

- **The reflector directory is a pane of the window, not a sheet.** The
  magnifying glass beside the dial field now swaps the window over to the
  reflector list the same way the gear swaps it to Settings, and the same Back
  chevron — and the same ⌘[ — brings you home. Picking a module is still the
  second step, with its own Back to the list. Nothing about a directory you are
  browsing is modal, and a sheet floating over a popover was one layer of chrome
  more than the job needed.

## 0.1.8beta — 2026-08-28

The big one: astar can find a reflector it doesn't already know, and it can talk
to D-Star.

### Added

- **A reflector directory.** 3,188 reflectors across D-Star, M17, YSF, NXDN, P25
  and URF, searchable inside the app — no account, no API token, no network
  round-trip when you dial. A magnifying glass beside the dial field opens a
  search sheet; pick a reflector, pick a module, and the dial field fills in. It
  never connects for you: dialling stays a deliberate second action.

  The list ships inside the app, so a first launch with no network still has a
  complete directory, and refreshes itself **at most once a week** — the cadence
  is published by the data, not hard-coded, so it can change without an astar
  release. Settings gains a **Reflector directory** section with the counts, when
  it last synced, when it next will, and a **Sync Now** button.

- **Dial a reflector by name.** Type `XLX836 A` or `M17-002 A` instead of an
  address. The directory gets first refusal on the text and the address parsers
  only see what it doesn't recognise — so a reflector name can never be mistaken
  for a hostname and quietly resolved to something else.

- **D-Star.** A D-Star entry in the network switcher, reflector-and-module
  dialling against those 943 D-Star reflectors, and the callsign of whoever is
  talking shown under the connected-node line along with any slow-data message.

  D-Star voice is AMBE and astar ships no software vocoder, so the entry appears
  only while a **ThumbDV** dongle is attached. That is the honest gate: an entry
  that always failed to connect would be worse than no entry. (The probe runs
  once at launch, so a dongle plugged in afterwards needs a restart.)

- **Module pickers that ask rather than guess.** On D-Star the module *is* the
  room, and the registries publish no list of active ones — so astar offers the
  letters and says plainly that it cannot tell which are live. It never fills one
  in for you. Where a reflector does publish its modules (M17, URF), those are
  what you are offered. The module you last used on a reflector is remembered and
  shown marked on your return — a recollection you can see and change, not a
  default applied behind your back.

### Fixed

- **`XRF002` dialled the wrong reflector.** Some XLX reflectors carry an
  `XRF`-form alias that is also the real name of a *different*, standalone
  reflector — 44 names collided this way, and typing one reached whichever entry
  the directory happened to index first. `XRF002` reached a reflector in China
  rather than the one in the US that actually bears the name. Names that mean two
  reflectors are no longer published as aliases; the reflector keeps its own
  name, and the wire callsign it needs is unaffected.

- **The volume control had no effect on D-Star.** D-Star was never wired into
  the audio-preference fan-out, so it played at full scale while every other
  network sat at whatever you had set — which is why it came out louder than
  the rest. Output gain and RX levelling now reach a D-Star session, both when
  you connect and when you change them mid-QSO.

- **D-Star transmissions addressed the destination reflector.** The `RPT1`/`RPT2`
  header fields now carry the reflector being called, derived from its published
  hostname or taken from the directory when it is only reachable by IP — rather
  than going out blank.

### Changed

- **One callsign, not one per network.** M17 sends it in every frame and D-Star
  puts it in every header, and it is the same callsign — so it is one field, and
  the prompt names whichever network you are on. Nothing to re-enter; what you
  had is what it uses.

- Reflectors are searchable under **every name they answer to**. One XLX box is
  `XLX836`, `XRF836`, `REF836` and `DCS836` at once, and any of those now finds
  it.

- The documentation site was rewritten to be technical rather than promotional,
  `astar-server` got its own page saying plainly that it is a work in progress,
  and the changelog you are reading is now published there too.

## 0.1.7beta — 2026-08-22

One fix, in the status row at the top of the popover.

### Fixed

- **The round-trip time no longer shows a wrong number when the window is
  narrow.** Compacting the window horizontally squeezed the `ms` readout until
  it broke one character per line into a vertical strip, and — after a first
  attempt at protecting it — until it clipped to a single digit. A latency
  figure clipped to its first digit is not a cosmetic defect: `9`, `93` and
  `935` ms describe three very different calls, and nothing on screen showed it
  was truncated.

  The readout is now drawn at its full width or not at all, and the space it
  would have taken goes back to the connected-node name, which regains
  characters at narrow widths. It reappears by itself when the window is
  widened. On a narrow window with a long favorite name it stays hidden — a
  supplementary readout that is absent is honest; one that is truncated is not.

  Also fixed on the way: the connected-node name wrapped to a second line
  instead of eliding, which grew the card and pushed the level graphs down, and
  `Connected` itself could pick up an ellipsis while the row visibly still had
  room.

## 0.1.6beta — 2026-08-22

A small one, entirely about the two things a new user meets first: the app menu
and the About panel.

### Fixed

- **astar → Settings… no longer opens an empty window.** It opened SwiftUI's
  placeholder settings scene rather than astar's own settings. `0.1.1beta`
  shipped a fix for this that never took effect: it replaced the main menu at
  launch, and SwiftUI reinstalls its own menu afterwards and wins. The item is
  now removed at the source instead. Settings is where it has always actually
  been — the gear in the popover footer.

### Changed

- **The About panel says who wrote astar and where to find it.** It now carries
  `Copyright © 2026 Rob Ludwick. AGPL-3.0-only.` and links to the
  documentation, **the source on GitHub**, and AJ7HR on QRZ. AGPL-3.0-only asks
  that the source be reachable from the program, not merely published
  somewhere, and until now nothing in the app pointed at it.

  Both come from the app bundle rather than from code, so the panel reads the
  same however it was opened.

## 0.1.5beta — 2026-08-22

Your setup stops being trapped on one Mac. Configs, favorites and settings can
be exported to a file and imported back — in whole or in part — so a second Mac,
a rebuild, or handing a working rig to another operator is no longer a matter of
re-entering everything by hand.

### Added

- **Export and import your configuration** (Settings → Backup). Export writes a
  plain-text `.astarconfig` file; both ends are section-by-section, so one
  format serves a personal backup and something you share. The sections are
  saved configs (with their mic profiles), the node directory, audio and serial
  settings, callsign, and window state.

  **Callsign is its own tick box**, because it is the field that decides whether
  a file identifies you. Leave it off and an export is a rig anyone can use.

  Import **adds and updates; it never deletes**, and re-importing the same file
  is a no-op rather than a way to end up with everything twice. Node entries
  match on node number rather than id, so the same node is never stored twice
  and your own label and ★ survive an import. This is what makes it possible to
  take somebody's node list without adopting their microphone and serial wiring.

  **Your AllStarLink account is never exported.** It stays in the Keychain,
  there is no option to include it, and an import leaves existing credentials
  untouched. A test encodes a full archive and greps it for the password to
  keep that true.

- **A config version**, stamped into both an exported file and the preferences
  domain, so a future release can translate an old config rather than reject it.
  It marks translation, not change: adding fields or sections leaves it alone,
  and a version 1 file will keep importing. A real `0.1.4beta` export is kept in
  the test suite to hold that promise to something.

- **A favorite's node number is editable in place** (Settings → Favorites).
  Repointing a favorite used to mean deleting it and adding it again, which
  threw away its label, its ★ and its per-node talk-timer override.

### Fixed

- **Two audio devices with the same name no longer both appear selected.** An
  ICOM IC-7300 and an AllScan UCI150 both enumerate as "USB Audio Device", and
  astar identifies devices by name — so of two same-named devices exactly one is
  reachable, and offering both was offering a choice that does not exist. The
  picker now lists one entry per distinct name, marks an ambiguous selection with
  an orange name, a red outline and a warning triangle, and explains what to do
  about it: renaming a device in Audio MIDI Setup is stored against that device
  and fixes it for good.

  The underlying repair — identifying devices by their stable CoreAudio UID
  instead of their name — is tracked as `astar-uid`. Until then, a saved device
  name still binds to whichever same-named device the system enumerates first.

### Documentation

- **[Saved configs, backup and transfer](https://rcludwick.github.io/astar/macos/configs/)** —
  what a config contains, where it is stored, what export and import do and do
  not carry, and the config-version rule.

## 0.1.4beta — 2026-08-18

M17 now works on a Mac that has never seen Homebrew. That was the whole point
of this release: `0.1.3beta` offered an M17 network picker that could not
actually open a codec, because the Codec 2 library it needed was something you
had to install yourself.

### Added

- **Codec 2 is linked into the shipped app**, so M17 works out of the box.
  astar still prefers a system `libcodec2` if you have one and only falls back
  to the linked copy, so nothing changes for anyone who installed it via
  Homebrew. Verified as a controlled experiment on a Mac with Homebrew's
  `codec2` uninstalled: the runtime-only build reports M17 unavailable, the
  shipped build reports it available.

  This is the only LGPL code in astar, it is unmodified, and it is deliberately
  never part of a default build — see `LICENSE-EXCEPTIONS.md` for the Codec 2
  notices and the written offer, and `ci/guard-codec2-licensing.sh`, which
  fails the build if it ever leaks into a default feature set.

- **An App Store distribution exception** under AGPL-3.0 §7, scoped to Rob
  Ludwick's own copyright and removable exactly as §7 allows. astar stays
  AGPL-3.0-only; the exception exists so the same source can eventually ship
  through the App Store, whose terms conflict with the bare AGPL. It grants no
  rights over Codec 2, which is not Rob's to relicense — and nothing here stops
  you modifying Codec 2 and rebuilding astar, which the notices say in as many
  words.

- **A first-run walkthrough** in the docs — install, account, audio levels, the
  four ways to key up, first contact. Written from the questions an outside
  tester actually asked over a week rather than from what seemed obvious from
  the inside.

### Fixed

- The CodeQL workflow could hang for 25 minutes on its own `apt-get` step
  against an unreachable Ubuntu mirror. The step is now bounded and retried,
  and reports what happened instead of stalling the run.

## 0.1.3beta — 2026-08-17

Everything here is about the first ten minutes with astar. `0.1.2beta` fixed
Settings being unreachable; this fixes Settings being *findable but silent* —
you could open it and still not learn that an AllStarLink account is the thing
standing between you and a call.

### Added

- **Settings opens by default when no AllStarLink account is configured.**
  Without one the dial field is disabled, so the call UI is a form that cannot
  be typed into. astar now lands on Settings instead, from every route into the
  window — the menu-bar asterisk, the Dock icon, and `Cmd-,`. It stops the
  moment an account is saved.

- **A first launch with no account raises the window on Settings** — once.
  astar is a menu-bar app, so a new user otherwise sees an asterisk and nothing
  else. It happens a single time: M17 needs no portal login, so running astar
  without an AllStarLink account is perfectly legitimate and is not nagged at.

- **The account password is outlined in red** when it is empty with nothing
  saved, or when the portal rejected the last token test, with the reason
  underneath.

  An empty box on an account that *is* saved stays unmarked. astar never
  pre-fills the password — it lives in the Keychain and the field reads
  "re-enter to change" — so flagging that would tell you your working
  credentials are broken.

- **Settings now says what a missing account costs you:** AllStarLink is
  unavailable without one, because dialling a node signs in to your
  allstarlink.org account and there is no guest access. M17 is unaffected.

### Fixed

- CodeQL had never completed a single run. cpal's Linux backend builds against
  ALSA and the hosted runner ships no ALSA headers, so the build died before
  analysis started. Invisible from a Mac, where cpal uses CoreAudio.

## 0.1.2beta — 2026-08-17

Both fixes here came out of the first outside report against the `0.1.1beta`
DMG, from a tester who had never built astar from source — so he met the app
exactly as a new user does, and hit two walls in a row.

### Fixed

- **Settings opened an empty window.** astar spent its life as an `LSUIElement`
  accessory, which has no application menu. The Dock icon added in `0.1.1beta`
  promotes the app to a regular one, and that handed it a menu bar whose
  `Settings…` item was still wired to the placeholder empty scene the app used
  to satisfy SwiftUI's "an App must have a Scene" requirement. Choosing it
  opened a window with nothing in it. astar now builds its menu explicitly, and
  `Cmd-,` opens the real settings pane — the same one the popover's own settings
  button shows, not a second copy.

- **A fresh install invented a config for hardware you may not own.** With no
  saved configs, astar seeded one named after the AllScan UCI150 and put it on a
  serial hardware profile, whether or not that interface had ever been plugged
  in. Meanwhile the entry that described plain system audio was filtered out of
  the settings list and never appeared at all.

### Added

- **A built-in `System Default` config**: your Mac's current input and output,
  no serial PTT. It is always present, can't be deleted, sits at the top of
  Saved configs, and is what a fresh install starts on and stars as its launch
  default.

  Existing setups are left alone. If you already have saved configs but never
  set a launch default, astar still applies nothing at startup — making System
  Default win there would reset your devices and switch off your serial PTT on
  every launch.

- **A real menu bar.** `About astar` with links to the documentation and to
  AJ7HR on QRZ; `Settings…` on `Cmd-,`; a standard Edit menu, so `Cmd-C` /
  `Cmd-V` / `Cmd-A` work in the account, node, and config fields; Window; and a
  Help menu linking the documentation site, the issue tracker, and QRZ.

- **`Report an Issue…` in the Help menu**, pointing at the public repository's
  issue tracker. Nothing in the app used to say where a bug should go.

## 0.1.1beta — 2026-08-14

### Added

- **A Dock icon for the macOS app**, on by default, with a `Show in Dock` toggle
  in the status item's right-click menu. astar has had a real main window for a
  while; it now has the Dock presence and Cmd-Tab entry a windowed app is
  expected to have. Turning it off returns it to menu-bar-only, and that choice
  sticks across launches.

  The app still launches as an `LSUIElement` accessory and promotes itself
  afterwards, so anyone who turns the icon off never sees it flash on at startup.

- **Clicking the Dock icon opens the astar window.** It shows the window, it
  never hides it — a second click on a Dock icon is not a close button.

- **M17 in every default client build.** The macOS and Iced clients ship the M17
  network without a feature flag.

### Fixed

- The `Show in Dock` toggle applied only after a restart. Under
  `@NSApplicationDelegateAdaptor`, `NSApp.delegate` is SwiftUI's own wrapper
  delegate rather than the app's, so the status item's `as? AppDelegate` cast
  silently produced nil and the apply step never ran. The activation-policy
  change now lives on a stateless type both callers own outright.

### Changed

- CI moved to a private development repository with a self-hosted runner; the
  public repository is the release target and carries no runner. Both workflow
  files exist in both repositories and are guarded on `github.repository`, so
  each is inert in the wrong one.

- Documentation is published to GitHub Pages on merge to `main` in the public
  repository.

### Documentation

- Stopped claiming the macOS app has "no Dock icon and no main window". The main
  window has existed for some time; the Dock icon now exists too. Corrected in
  the README, the site front page, the macOS page, and the build guide.

- Brought the site in line with the README on D-Star, and stopped
  `.github/README.md` shadowing the front page.

## 0.1.0beta — 2026-08-11

First tagged version, and the point at which astar became one repository: the
client and the `iaxclient-rs` engine were merged into a single AGPL-3.0-only
cargo workspace with one git history.

What that version contains:

- **astar-lib** — the engine. IAX2, M17, and D-Star protocol work, codecs,
  audio, PTT, the station facade, and a C ABI.
- **The macOS client** — a SwiftUI menu-bar app over that engine.
- **The Iced client** — the Windows and Linux front-end, sharing the same core.
- **astar-server** — the headless node daemon.

No binaries were published, then or since. `just dmg` produces a local, unsigned
disk image; building from source is the only install path.
