---
icon: lucide/shield-alert
---

# On-air safety

astar keys real radio transmitters. This page documents operator
responsibilities, built-in transmission safeguards, and keying limits.

## You are the licensed operator

Operating astar requires an **appropriate amateur radio license for your
jurisdiction**. The control operator is responsible for every transmission their
station makes, including transmissions initiated by software on their behalf.

Station identification, band and mode privileges, third-party traffic rules, and
unattended-operation rules are the operator's responsibility. astar does not
enforce callsign rules, license class limits, or local regulations.

## Never transmit autonomously

!!! danger "The rule"

    **Connecting to a live node or reflector and keying a transmitter are
    deliberate human actions.** No script, scheduled job, automated test, or
    agent may perform them.

In this project:

* Automated tests must not key a transmitter and must not connect outside
  `127.0.0.1`. Self-hosted loopback targets (such as a local parrot or local
  reflector) are the only permitted test destinations.
* Hardware-touching test suites **skip by default**. They run only when
  `IAX_THUMBDV_TESTS=1` is set explicitly so machines with a dongle attached can
  opt in without enabling them in CI.
* Remote keying via astar-server's [`POST /key`](../server/control-api.md#ptt)
  is an operator-supervised action on a loopback-bound control port, not an
  automation hook.

## Two guards that must not be removed

These safeguards prevent unattended or accidental transmissions and must not be
bypassed.

### Only trusted vocoder sticks are opened

The engine opens a vocoder port only when its USB identity is one it
recognises **and** its USB serial number is on the operator's trust list,
configured in [Settings → Hardware](../macos/hardware.md#vocoder-sticks) or in
`node.toml`'s `[vocoder]` table for the daemon. An empty trust list opens
nothing and scans nothing.

The identities that count are:

* an FTDI `0x0403:0x6015` device (the FT-X chip in a DVstick or ThumbDV);
* a [xombe stick](../macos/hardware.md#a-xombe-stick), but only when its USB
  ID, its manufacturer (`x0rro`) and its product name all match one of the
  firmware's builds. A bare FTDI cable that happens to share a chip with a
  xombe build does not count.

Many radio CAT/PTT cables use the same FTDI chip as a vocoder stick and
enumerate identically over USB. Opening a USB radio interface's tty **asserts
RTS**, which is commonly wired to the radio PTT line. Scanning every matching
port would key any radio connected to such a cable.

Clicking **Use This Stick** is the only operation that opens an FTDI stick's port before it
is trusted. It is always initiated by the user after confirming the device is not a radio
cable, and it holds DTR and RTS low before writing anything.

There is one exception. A device whose USB identity is a xombe stick's own
(`2e8a:0009`, made by `x0rro`, product `xombe-stick`) is opened briefly to check
it, without a click, while Settings → Hardware or the setup wizard's dongle page
is open. That identity is never a radio cable's, and it has no radio-key line.
Everything else waits for **Use This Stick**.

Opening a xombe stick at 1200 baud restarts it into its bootloader, so the
serial layer refuses that speed outright. Nothing is damaged, but the stick
stops answering until it is replugged.

`IAX_THUMBDV_PORT` narrows selection among trusted ports. It can **never** add a
port: specifying a port whose serial number is not trusted causes the open to
fail.

### The daemon refuses to key during a D-Star session

`astar-server` refuses remote key commands while a D-Star session is active:

```
refusing to key: a D-Star session is active and
D-Star transmit is not remotely keyable
```

D-Star cannot be keyed remotely through the daemon, and this check is enforced
at the caller so it cannot be bypassed by reaching the station directly. IAX2
and the console's own M17 client session are remotely keyable; the node's M17
*monitor* has no transmit path toward the reflector, and `POST /key` cannot
reach it.

## How keying is limited

astar accepts keying from multiple sources simultaneously: the on-screen PTT
button and Spacebar, VOX, the PTT switch on a USB radio interface, a
[Bluetooth PTT button](../macos/bluetooth-ptt.md), and the key command of
astar-server, the Python binding, and the CLI's `dstar-listen`. The engine
combines these sources and enforces the Bluetooth lease, the transmit timeout,
and release-to-re-arm latches on its own thread, independent of the app UI, UI
timers, or the Bluetooth stack. Faster link-loss detection for the Bluetooth
button runs in the app, backed by the engine's lease.

### Sources combine

Transmission stays active while any source holds the key. Releasing one source
does not interrupt another that is still held: VOX going quiet does not unkey a
handset whose PTT switch is pressed.

### The on-screen button is the universal stop

Pressing the on-screen PTT button, or Space, while another source holds the key
immediately stops transmission. With VOX enabled, the call card shows the VOX
indicator instead of the PTT button, and the indicator is not clickable; Space
acts as the stop while the astar window is focused. Enabling **TX disabled —
listening only** stops transmission immediately, and disabling it again does not
key. astar-server's [`POST /unkey`](../server/control-api.md#ptt) also stops
transmission.

### Release to re-arm

After any forced stop, a source that was holding the key cannot key again until
it has been released (button released, PTT switch up, or VOX quiet). A
reconnect, wake from sleep, or new call never keys automatically, and a button
held across the end of one call does not key the next.

A Bluetooth button that was **up** when its link dropped requires no release:
once astar reconnects, the next press keys normally. A button that was down at
disconnect, or down when the link returned, is latched: release it first, and
the following press keys normally. astar-server's `/key` is latched only by the
transmit timeout described below.

### Sending a picture

The macOS app can [send an SSTV picture](../macos/sstv.md#sending-a-picture),
which keys the transmitter by itself until the picture has gone out. These rules
keep that in a person's hands:

* **Off until you turn it on.** The engine refuses to send a picture until
  **Show Send Picture** is on in Settings → SSTV → Advanced. The switch is not
  part of exported configs, so importing one cannot turn it on.
* **Started only by pressing Send.** Send has no keyboard shortcut of its own,
  and there is no remote command or schedule for it. Like any button, it can
  be pressed from the keyboard once you have tabbed to it, with Space for
  example, which is why Space is not push-to-talk while the sheet is open.
  `astar-server`, the net recorder, the CLI, and the Python binding have no way
  to send a picture.
* **Easy to stop.** **Stop** on the card, any push-to-talk press, and
  listen-only mode all end it. The push-to-talk press is used up by stopping the
  picture and must be released before it can key.
* **VOX stays out of it.** Sound at the microphone neither stops the picture nor
  keys until it has ended.
* **Under the transmit timeout.** A picture longer than the timeout below is
  refused before anything is keyed.

### The Bluetooth lease

A Bluetooth button hold uses a 1.5-second lease renewed by the app every 250 ms
while the button is pressed. If renewals stop (for example, if the app hangs or
the Bluetooth stack stalls), the engine unkeys when the lease expires.

Separately, the app monitors the link and detects a dropped connection in about
2.5 seconds, faster than the OS timeout. If the app or Bluetooth stack stalls,
the engine's 1.5-second lease acts as the backstop, and the transmit timeout
backs up all sources.

### The transmit timeout { #the-transmit-time-out }

astar stops transmitting after a configured continuous duration on air,
**regardless of which source is keying**.

* **One clock for the entire over.** The timer starts when the radio keys and
  resets only when the radio unkeys. Handing off from Space to the Bluetooth
  button mid-over does not reset it.
* **1 to 10 minutes, default 2, never off.** Configure it in Settings →
  **Transmit** → **Transmit time-out** in whole minutes. The engine rejects
  values outside 1–10 minutes (including 0) from all clients and bindings and
  keeps the previous value. A config file containing 0 loads as 1 minute.
* **Stops all sources.** Every source holding the key is released and must
  re-arm before keying again. The banner displays "Transmit stopped after 2
  minutes. Release to talk again." with the configured minute count.
* **Global setting.** One value applies across the app (not per config) and is
  included in config exports with other audio settings.
* **Applies to astar-server and other clients.** `astar-server` has no setting
  for it and uses the 2-minute default: a
  [`POST /key`](../server/control-api.md#ptt) held past 2 minutes unkeys, and
  subsequent `/key` calls return
  `ptt source is latched: release it before keying again` until `/unkey` is
  sent. Only a timeout requires `/unkey`: a rejected `/key` (no active call)
  does not latch, and a `/key` held when a call ends is released on hangup so
  the next call's `/key` succeeds. The Windows/Linux client and the CLI's
  `dstar-listen` also use the 2-minute default with no setting or banner.
  `astar-cli dial` and `parrot` key the IAX2 call directly below the station
  layer, so neither the arbiter nor the transmit timeout applies to them. Python
  scripts use the 2-minute default unless they call `Station.set_tx_timeout_ms`
  (60,000–600,000 ms; 0 is rejected).
* **Limits network transmit only.** The radio PTT line of a USB radio interface,
  which astar keys while remote audio is arriving (see
  [PTT wiring](../macos/hardware.md#ptt-wiring)), follows incoming traffic and
  is not governed by this timer.
* **Distinct from VOX Hang Timeout.** Hang Timeout is how long VOX stays keyed
  after speech stops; the transmit timeout is the maximum continuous time on
  air. VOX re-arms after remaining quiet for its Hang Timeout.

D-Star also enforces its own 5-minute network timeout; whichever limit is
shorter fires first.

## Listening is always safe

For receive-only operation, astar provides **TX disabled — listening only**
mode, and links can be established as monitor-only (`*2` or
`"action": "monitor"`), which receive without keying. `astar-server` can also
monitor an M17 reflector ([`POST /m17`](../server/control-api.md) or
`/dial m17`), sending only keepalive packets and never audio to the reflector.

!!! warning "A monitored M17 reflector is relayed to your links"

    The M17 monitor is receive-only toward the reflector, not toward your own
    network. Audio it receives is mixed into the node's conference and relayed
    to every linked AllStar node and connected EchoLink station; any linked node
    with a radio transmits it on the air. Monitor only reflectors whose traffic
    you are authorized to rebroadcast, and follow your license's retransmission
    rules. See
    [Configuration](../server/configuration.md#m17-receive-only-m17-reflector-monitor).

## Secrets

Node secrets and portal passwords are **connect/init arguments only**. They are
never stored on a station, never included in snapshots, events, or errors, and
never written to logs. Keep secrets out of committed config files, bug reports,
and screenshots.
