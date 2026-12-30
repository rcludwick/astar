---
icon: lucide/rocket
---

# First run: from download to your first contact

This guide covers the steps from downloading `astar.dmg` to hearing a repeater and transmitting back. A **setup wizard** asks for what astar needs one step at a time. It opens by itself the first time you launch astar with no AllStarLink account saved, and you can open it any time from Settings. The first section below describes it. The numbered sections after that explain the same settings in full, for when you want the detail or prefer to set things by hand. Setup takes about ten minutes, mostly for configuring audio levels.

!!! danger "You must be a licensed amateur"

    These steps key a real transmitter on an amateur band. **An appropriate amateur radio license for your jurisdiction is required**, and as control operator you are responsible for every transmission your station makes, including those initiated by software on your behalf.

    astar does not know your license class, band and mode privileges, or local identification rules. Read [On-air safety](../about/safety.md) before transmitting.

!!! info "What you need"

    * **An amateur radio license** and a callsign you are authorized to use.
    * A Mac running **macOS 14 (Sonoma) or later**, Apple Silicon (`astar.dmg`) or Intel (`astar-intel.dmg`). The last release for macOS 13 is 0.1.27-beta.
    * An **AllStarLink account** on [allstarlink.org](https://www.allstarlink.org/) with at least one node number assigned to your callsign.
    * A **headset** (USB or Bluetooth). Optional, but recommended for the reasons in [Set your audio levels](#3-set-your-audio-levels).

## 1. Install

Download **astar.dmg** from the [releases page](https://github.com/rcludwick/astar/releases/latest), open it, and drag `astar.app` to Applications. The app is signed and notarized, so it opens with a standard double-click without a Gatekeeper override.

The setup wizard's Sound step explains why astar needs **microphone access** and asks from its own button, so macOS's prompt never comes as a surprise. Allow it; without microphone permission, the input reads digital silence and you will transmit dead air. If you dismissed the prompt, enable it in *System Settings → Privacy & Security → Microphone*.

Click the **rainbow asterisk** in the menu bar to open the client popover. On a first launch with no AllStarLink account saved, it opens on the setup wizard.

## The setup wizard

The wizard is a narrow pane inside astar's own window. It shows one question at a time, with **Back**, **Skip** and **Continue** along the bottom. **Continue** saves what is on the page and moves on. **Skip** moves on without saving that page, so every step can be left for later. Return does Continue, ⌘[ does Back, and Escape leaves the wizard. Whatever you have saved stays saved when you leave.

!!! note "The wizard never connects and never transmits"

    Setup does not dial any node, join any network or key your transmitter. The only traffic it sends is from a **Test** button, and only when you click it. Passwords you type go to the macOS Keychain and nowhere else: they are not kept in preferences, not written to logs, and not included when you export your settings.

The steps run in this order.

1. **Callsign.** Type your callsign. You need an amateur radio licence to transmit, but listening needs none, so you can skip this step. Each network that needs a callsign says so on its own page.
2. **Sound.** Choose what you listen and talk with: this Mac's own speakers and microphone, a headset, or a USB radio interface such as the AllScan UCI150. Pick the microphone and speaker, then speak and check that the level bar moves. **Play a sound** plays a short test tone on the speakers you chose. It is refused while a call is up, and for a USB radio interface, whose speaker output goes to the radio and could send the tone on the air. The step also asks macOS for microphone access if you have not given it.
3. **Push-to-talk.** Choose how you key up. With a USB radio interface the button on the microphone or the interface does it, and nothing opens on this step: the interface's serial line opens when the Sound step's **Continue** saves it, and only after you press **This is my UCI150** there. A Bluetooth button such as the Inrico B02PTT is set up here too, and Bluetooth is not asked about until you choose one. Some buttons need macOS's **Input Monitoring** permission; the step explains why before it asks. No call is up during setup, so pressing the button here only checks that astar sees it. To talk hands-free, turn on VOX later in Quick settings (see [Choose how you key up](#4-choose-how-you-key-up)).
4. **Networks.** A list of the networks this build of astar offers, each with one line on what it needs. Tick the ones you want. DMR, System Fusion and NXDN are listen-only, and P25 is marked in testing. A network that already has saved settings shows a **Set up** badge, and unticking it keeps what is saved.
5. **One page per network you ticked.** These ask for what that network needs:
    * **AllStarLink**: your account (see [Enter your AllStarLink account](#2-enter-your-allstarlink-account)), with a Test button for each of the two sign-ins. With nothing typed, Test uses the saved account.
    * **EchoLink**: your callsign and password. EchoLink sends the password unencrypted, and the page warns you of that. It has no Test button.
    * **DMR**: your network, radio ID and password. A saved password shows as **Saved in the Keychain**, with **Change** if you want a new one.
    * **D-Star** and **NXDN** have their own short pages. If you have no vocoder dongle, D-Star starts on the software vocoder.
6. **The dongle page.** When a network you ticked can use a vocoder dongle, such as a ThumbDV, you can set one up here. The page lists the dongles astar already trusts, plus any stick plugged in: a xombe stick is trusted at once, and any other waits for **Use This Stick**. astar opens a xombe stick briefly to check it while this page is open, and opens any other dongle only after you click that. The wizard cannot remove a dongle.
7. **Ready.** A summary with one line per network. A network you set up says what was saved, for example "Signs in as N0CALL." or "Software vocoder, on this Mac." A step you skipped says so, with a **Change** link that takes you back to it. Nothing on this page connects either. **Start using astar** closes setup and shows the dial card.

If you start a call while the wizard is open, it closes to the dial card, where the meters and the push-to-talk controls are.

### Running the wizard again

Open **Settings** (the gear button at the top right of the window) and press **Set up astar…** at the top. The wizard starts from its first step, and each page shows what you already saved. The button is off while a call or a dial is up, so hang up first. Running it again changes only the pages you press **Continue** on. Quitting part-way keeps everything you already saved, but the wizard does not resume: it opens by itself only once, so run it again from Settings, and it starts at the first step.

The rest of this page explains each setting the wizard sets, and the ones it leaves alone.

## 2. Enter your AllStarLink account

The wizard's AllStarLink page asks only for your password: it already has your callsign from step 1, and no node number is needed. You can also open Settings at any time from the gear button at the top right of the window.

At the **top** of the Settings page, fill in the *AllStarLink account* section:

| Field | What goes in it |
| --- | --- |
| **Callsign** | Your callsign, e.g. `N0CALL`. |
| **Node number** | A node number registered to your callsign. |
| **Account password** | Your **allstarlink.org website password**. |

!!! warning "This is the website password, not the node password"

    astar logs in to the AllStarLink *portal* to mint a connection token. Enter the password you use on the allstarlink.org website, not the per-node secret from a node configuration file. If you run a hardware node (such as a ClearNode or a Raspberry Pi running app_rpt), do **not** enter its node password here.

!!! note "Two ways in: WebTransceiver and AppAuth"

    AllStarLink has two sign-ins for apps like astar, and both use the same callsign and password, so there is nothing extra to enter. By default astar asks for a **WebTransceiver** token first and, if that fails for any reason, asks AllStarLink's newer **AppAuth** service instead (AllStarLink standard ASL002, released 2026-12-05). Either token is good for one call only, and astar fetches a fresh one each time you connect.

    AllStarLink stops issuing WebTransceiver sign-ins on **2027-06-03**. After that, the default keeps working through AppAuth with no change on your side. AppAuth also needs an identifier for this installation: astar makes a random one the first time it is needed and keeps it in its preferences. It is not a password, AllStarLink uses it only to limit how often one app can ask, and it is not included when you export your settings.

**Sign-in method (Advanced).** Under **Advanced**, below the Test buttons, **Sign-in method** picks which sign-in astar uses for every AllStarLink call:

| Choice | What it does | When to pick it |
| --- | --- | --- |
| **WebTransceiver, then AppAuth (default)** | WebTransceiver first; AppAuth only if that fails. | Almost always. |
| **AppAuth, then WebTransceiver** | AppAuth first; WebTransceiver only if that fails. | Once AppAuth is working for your account, or after 2027-06-03 to skip a sign-in that can no longer succeed. |
| **AppAuth only** | AppAuth alone; never contacts the WebTransceiver service. | To stop using WebTransceiver entirely. |
| **WebTransceiver only** | WebTransceiver alone; never contacts AppAuth. | To rule AppAuth out while troubleshooting. Stops working on 2027-06-03. |

The choice is saved with your settings and travels in an exported config (the **Audio, serial and sign-in settings** section); your password never does.

**Which node number to use:** Any node registered to your callsign. If you already run a hardware node on the air, request a **second** node number for astar. Two clients logging in as the same node will conflict over registration.

### Test your sign-in

astar saves the account a moment after you stop typing. Two rows then appear under the password, **WebTransceiver** and **AppAuth**, each with its own **Test** button. Click one, and astar signs in through that service alone, then throws the token away. It places no call. Each button tests its own service whatever **Sign-in method** is set to, so you can check that AppAuth works before WebTransceiver goes away.

| Result | What it means |
| --- | --- |
| **Signed in** | This sign-in works for your account. |
| **Wrong callsign or password** | AllStarLink refused them. The password field turns red too, unless the other sign-in worked: both use the same callsign and password, so then they are right, and this sign-in is refusing you for another reason. Otherwise, log in to allstarlink.org in a browser to check the password, and check your callsign under **Operator**. |
| **Signed in, but AllStarLink gave no token** | AllStarLink answered and did not refuse you, but sent nothing a call could use. Try the other sign-in. |
| **Too many tries. Wait a moment, then test again.** | AllStarLink limits how often one app can ask. |
| **Couldn't reach AllStarLink** | No usable answer came back. Check your internet connection, or try again later. This says nothing about your password. |
| **Finish the call first, then test.** | Your callsign or password has changed and isn't saved yet. Saving it hangs up the call you are on, so the test didn't start. astar also saves by itself shortly after you stop typing, so leave these fields alone during a call. |

You can test a saved account during a call. With the default sign-in method, one working sign-in is enough to connect. One test runs at a time, and changing your callsign or password clears both results.

## 3. Set your audio levels

Open **Quick settings** in the popover to configure audio devices and levels.

### Pick the devices

**Mic** and **Speaker** default to *System Default*, which follows the active macOS audio device. Selecting your headset explicitly is recommended so astar continues using it even if macOS changes the system default.

### Turn voice compression OFF while you set levels

Leave **Voice compression** off while adjusting gain.

Compression automatically raises quiet audio and limits loud audio to fit the transmit range. While useful on the air, it counteracts manual gain adjustments during setup. Set your raw levels first, then enable compression afterward if needed.

### Watch the meters, not the numbers

Speak normally into the microphone and watch the **Audio Level** bar:

* **Mic Level** sets the input gain. Adjust it so normal speech stays in the upper-middle range with the loudest peaks below the top. The default is 90%, leaving headroom for peaks.
* **TX Gain** is the final gain stage after compression. Increase it if compression alone does not give enough transmit level, or lower it if a hot microphone makes your audio too loud.
* **Vol** controls astar's speaker gain from 100% to 400%. It only boosts and does not attenuate below unity. Use it for weak incoming stations.

!!! tip "astar never touches your Mac's volume"

    All controls above are software gains inside astar. astar does not read or modify macOS output volume, the menu-bar volume slider, or *Audio MIDI Setup*. If a headset's master volume slider is grayed out in Audio MIDI Setup, the headset's USB descriptor does not expose a master control; this is normal and unrelated to astar. Adjust levels in astar instead.

### Jitter buffer — leave it on

**Jitter buffer** is enabled by default and should remain on for normal operation. Network audio arrives in 20 ms packets with uneven timing. The buffer holds a small cushion of packets so playback stays continuous; without it, network timing gaps cause audible stuttering.

The two sliders under the switch set the adaptive buffer range in milliseconds:

* **Min** (default 40) is the minimum cushion kept above measured jitter.
* **Max** (default 200) is the upper limit the buffer will not exceed, regardless of network conditions.

These defaults match Asterisk's jitter buffer so astar behaves consistently with AllStarLink nodes. The same buffer and Min/Max settings apply to [EchoLink](echolink.md#voice-quality) audio. **Raise Max** (for example, to 300 or 400 ms) if audio remains choppy on high-jitter paths such as satellite links, hotel Wi-Fi, or distant nodes. **Lower Min** toward 0 on clean paths if you want lower latency on the start of each transmission. Disable the buffer only for diagnostics.

While connected, the status line under the meters shows live buffer statistics: `jitter 12 ms · buffer 60 ms · lost 0 · late 0`. An `underruns` counter appears at the end if the speaker runs dry mid-transmission; watch this number when raising **Max** to troubleshoot choppy audio.

### Full duplex — headphones only

**Full duplex** lets you hear the channel while transmitting, so you can tell if another station is doubling with you.

Turn full duplex **off** when using a laptop's built-in speaker and microphone, because speaker output feeds back into the microphone and creates a feedback loop. Use full duplex only with headphones.

With headphones and full duplex enabled, watch for the green **RX** meter spiking while you transmit. That indicates another station is talking over you.

## 4. Choose how you key up

astar provides five ways to transmit. They combine: astar stays on air as long as any source is active, so releasing one source does not cut off another.

* **The TX button** in the popover: press and hold.
* **The Spacebar**: hold to talk. The astar window must have keyboard focus; astar does not capture the Spacebar globally. When typing in a text field, Space inserts a space and does not key.
* **VOX**: voice-activated transmit. Enable *VOX* in Quick settings. Two controls apply: **VOX** threshold (default −50 dB; drag left down to −58 for higher sensitivity) and **Hang Timeout** (default 500 ms, controlling how long transmit stays active during pauses between words). Click **Test** to view the **Audio Level** bar with the same loudness measurement VOX uses: the bar turns green when it reaches the orange threshold marker, which is the exact point where VOX keys. Stay silent first and set the threshold well above your room's noise floor so background noise does not key the transmitter. See [How VOX hears you](#how-vox-hears-you) for details.
* **A hardware PTT switch** on a USB radio interface: see [Hardware](hardware.md).
* **A Bluetooth PTT button**: the button on an Inrico B02PTT speaker-mic. Select it in Quick settings → Station → **PTT**, then press it once to confirm it. See [Bluetooth PTT button](bluetooth-ptt.md).

Each config supports one PTT device: a USB radio interface or the Bluetooth button, never both. The TX button, Spacebar, and VOX work alongside either.

**The TX button and the Spacebar also act as a stop.** Pressing either while another source holds transmit (Bluetooth button, radio PTT switch, or VOX) stops transmission immediately. The held source must be released before it can key again. When VOX is enabled, the TX button is replaced by the non-clickable VOX indicator; press Space (with the astar window focused) or enable **TX disabled — listening only** to stop transmitting.

### How VOX hears you

VOX distinguishes speech from background noise (fans, key clicks, Bluetooth pops) using two rules:

**It measures RMS loudness, not instantaneous peaks.** Every ~10 ms, macOS delivers a batch of microphone samples. A short click can have a peak as high as speech, so peak-based VOX would false-trigger. Instead, astar calculates the average power over the last 50 ms (*RMS* loudness, in dB below full scale). A 5 ms click contributes only a tenth of its energy to that window (about 10 dB quieter than its peak) and clears after 50 ms, while speech sustains the level.

**The sound must be sustained.** Loudness must remain at or above the threshold for 120 ms before VOX keys; dipping below resets the timer. Combined with the 50 ms window, sounds shorter than about 70 ms cannot trigger VOX regardless of volume, while short spoken words still key reliably.

To avoid clipping the first syllable during the 120 ms hold-in, astar keeps the last 250 ms of microphone audio in a *pre-roll* buffer while VOX is enabled and sends it first when keying. The far end hears the start of the word, delayed by a fraction of a second. Because this buffer belongs to the microphone rather than VOX alone, all keying methods (Space, TX button, radio PTT, and Bluetooth PTT) send the 250 ms pre-roll while VOX is enabled. Turning VOX off returns to sending only audio captured after key-up.

The threshold slider stops at −58 dB instead of −60 dB. astar's meters read −60 dB for silence and anything quieter; a −60 dB threshold would stay continuously keyed in a silent room. Readings of −60 dB never trigger VOX.

**Upgrading from astar 0.1.20-beta or earlier:** Earlier versions compared the threshold against peak levels, which read about 10 dB higher than RMS for both speech and room noise. On first launch, newer versions automatically shift saved thresholds down by 10 dB once (−40 becomes −50, clamped at −58). Thresholds in saved configs and imported `.astarconfig` files from older versions are converted the same way. If VOX sensitivity feels different after upgrading, adjust the slider and check with **Test**.

**Transmit timeout.** Regardless of keying method, astar stops transmitting after a configured limit (2 minutes by default). One timer governs the entire transmission, so switching from Space to the Bluetooth button does not reset it. Configure the limit in Settings → **Transmit** (1 to 10 minutes; it cannot be disabled). This setting applies across all configs and is included in config exports. It is separate from VOX **Hang Timeout** (which controls how long VOX holds after you stop speaking). In the app, the setting caption reads:

> Stops transmitting after this long on air, whatever is keying: on-screen button, Space, serial, Bluetooth or VOX. Release, or stop talking, to transmit again.

See [How keying is limited](../about/safety.md#how-keying-is-limited) for the full set of safety limits.

**Listen-only mode.** Enabling **TX disabled — listening only** hard-mutes transmit across all sources, including the Bluetooth button. Enabling it mid-transmission stops all active keying immediately, and disabling it does not resume transmitting until you key again. Use it when monitoring a net or tuning VOX thresholds.

## 5. Make a contact

In the popover, enter a node number in the dial field and click **Connect**. You can find a local repeater or hub on the AllStarLink [node list](https://www.allstarlink.org/nodelist).

Connected nodes are saved automatically under **recents** (up to ten). Click the star icon to save a node as a **favorite** with a custom name (such as "Local 2m" instead of `51234`). Favorites are unlimited. Both lists are accessible from the list button beside the dial field across all networks; see [Favorites and recents](favorites.md).

Listen first, then key up and identify.

### Dialing a node at its address

Normally, astar queries AllStarLink for a node's address and dials the returned IP. This can fail when calling your own node on a local network if your router does not support *NAT hairpinning* (routing internal traffic back through the public IP).

In that case, enter the node number, `@`, and the reachable address:

| You type | What happens |
|---|---|
| `55553` | astar looks up node 55553 on AllStarLink and dials that address. |
| `55553@192.168.1.50` | astar dials node 55553 at 192.168.1.50 on the default AllStarLink port (4569). |
| `55553@mynode.example.com:4570` | astar dials node 55553 at that hostname on port 4570. |

Both parts are needed: the address specifies the host, and the node number identifies which node on that server to connect to (one AllStarLink server can host multiple nodes). If you enter only an address, astar still dials it and displays a caption suggesting that you add the node number. A stock AllStarLink node answers a call without a node number, plays its greeting, and hangs up. An astar-server node accepts the call either way.

Nodes dialed with `@address` are saved in recents and favorites exactly as typed, so redialing uses the same address.

## Things worth knowing early

**Where your settings live.** Preferences (devices, gains, VOX, favorites, audio configs) are stored in `~/Library/Preferences/com.aj7hr.astar.plist`. Your portal password is stored separately in the login Keychain under `com.astar.app`.

You can export and import settings in whole or in part to transfer them to another Mac; see [Audio configs, backup and transfer](configs.md). Your portal password is never exported and must be entered again on the new Mac. Cloud or network-drive sync is not supported.

**Mic profiles.** Click **+** next to Mic Profile in Quick settings to characterize a microphone (measuring its noise floor and notching out hum and whine) and save the result as a named profile. Run this once for each microphone you use regularly. [The mic analyzer](mic-analyzer.md) explains the steps and the graph, in 2D and in 3D.

**Configs.** A config groups a device pair, gains, and a mic profile under a name. **System Default** is the built-in default config. Save your headset setup as its own config, and you can switch between rigs with one choice: in Quick settings, click the button beside **Config**, which shows the name of the config in use, and pick another from the list that opens under it.

**Other networks.** The network picker appears once more than one network is available. **M17** requires no extra hardware and dials reflectors as `host[:port]/module`. Set your callsign before keying on M17; AllStarLink identifies by node number instead.

**D-Star** uses a hardware vocoder dongle by default, so it appears in the network picker only while a configured dongle is attached (see [Settings → Vocoders](vocoders.md)). Without a dongle, select **Software** for D-Star on that same page to enable it. See [Digital voice](hardware.md#digital-voice).

**Bluetooth and AirPods.** Bluetooth headsets appear in the microphone and speaker lists (**In** and **Out** in Quick settings) like any other audio device, with two limitations. First, when macOS activates a Bluetooth headset's microphone, it switches the link to hands-free voice mode, which lowers playback audio quality; this is standard macOS/Bluetooth behavior and affects all apps. For better receive audio, use a wired or USB headset. Second, Bluetooth adds latency, so set a longer **Hang Timeout** for VOX than you would on USB.

AirPods stem presses cannot be used as PTT because macOS does not expose those events to third-party apps. Use **VOX** with AirPods.

For a dedicated Bluetooth PTT button, astar supports the **Inrico B02PTT** speaker-mic. Its button communicates over Bluetooth LE while its mic and speaker pair as a standard Bluetooth headset. See [Bluetooth PTT button](bluetooth-ptt.md).

**Getting help.** Report bugs and request features at [github.com/rcludwick/astar/issues](https://github.com/rcludwick/astar/issues).

---

*73 — [AJ7HR](https://www.qrz.com/db/AJ7HR)*
