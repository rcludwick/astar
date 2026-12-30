---
icon: lucide/globe
---

# EchoLink

EchoLink is a VoIP network for licensed amateur radio operators. Active stations
include individual computer and mobile users, radio links, repeaters, and
multi-station conference servers. Each station has a callsign and an assigned
**node number**. You connect by selecting a station from the EchoLink directory
or entering its callsign or node number, then operate with push-to-talk just as
on AllStarLink.

In astar, EchoLink is one of the choices in the network picker and uses the same
dial row as other networks: a text field, magnifying glass (station browser),
saved-nodes menu, star (favorites), and **Connect**.

## Before you start: register and validate your callsign

EchoLink restricts access to licensed amateurs. Before astar can log in, your
callsign must be **registered** and **validated** with EchoLink. Both steps are
completed once outside astar:

1. **Register** by signing in once with an official EchoLink app (such as the
   free EchoLink iPhone app) using your base callsign with no suffix and a new
   password. The app will report that the callsign is not yet validated; this is
   expected.
2. **Validate** your license on EchoLink's
   [validation page](https://www.echolink.org/validation/). For a US license,
   upload the official copy from the FCC License Manager (a "reference copy" is
   not accepted). Requests are reviewed manually by volunteers, so approval is
   not immediate. For other countries and alternative proof methods, see
   EchoLink's
   [validation FAQ](https://secure.echolink.org/faq_validation.htm).

Once validated, your callsign works in any EchoLink client, including astar.

!!! warning "EchoLink sends your password unencrypted"

    EchoLink's protocol transmits your password in plain text over the network,
    and astar cannot change how EchoLink's servers operate. Anyone able to
    observe traffic between your Mac and EchoLink can read it. Use a unique
    password that you do not reuse elsewhere.

## Logging in

EchoLink requires an active login before you can place a call. Enter your
callsign and password once in **Settings → EchoLink** (see below).

Select **EchoLink** in the network picker. A status line beneath the dial row
shows your login state and the corresponding action button:

| What the line says | What the button does |
|---|---|
| *Add your EchoLink callsign and password in Settings to connect.* | **Open EchoLink Settings…** opens the EchoLink section in Settings. |
| *Not logged in to EchoLink.* | **Log In** logs in with the credentials saved in Settings. |
| *Logging in as KX7ABC…* | **Cancel** aborts the login attempt. |
| *Logged in as KX7ABC* | **Log out** removes your callsign from the EchoLink directory. |

Logging in connects to EchoLink's directory service, publishes your callsign in
the station list, and downloads the list of active stations. It does not call
any station until you click **Connect**.

### The password is kept in your Keychain

astar stores your EchoLink password in the macOS Keychain alongside your
AllStarLink credentials. It is never written to settings files, exported configs,
or logs. The dial card has no password field; **Log In** always uses the
password saved in Settings.

### Logging in when astar starts

**Log in automatically** in Settings → EchoLink is independent of saving the
password. It becomes available once a password is saved. When checked, astar
logs in to the EchoLink directory shortly after launch without calling any
station.

## The EchoLink section in Settings

Configure EchoLink in **Settings → EchoLink**, directly below the AllStarLink
account section. Callsign, password, and automatic login are edited only here;
the dial card and station browser use the saved credentials.

The section contains the following fields:

* **Status**: *Not logged in*, *Logging in as KX7ABC…*, or *Logged in as
  KX7ABC*, matching the status line under the dial row.
* **Callsign**: the callsign used for EchoLink. It can only be edited while
  logged out. Because **Log in automatically** is per-callsign, switching to a
  callsign with no saved password turns it off.
* **Password**: the saved password for the callsign above. The field starts
  empty and shows *Saved — re-enter to change* when a password is stored. Click
  the eye button to read and display the saved password from the Keychain as
  plain text; click it again to hide it. Typing a new password replaces the
  saved one.
* **Log in automatically**: logs in to EchoLink automatically on launch. Enabled
  once a password is saved for the current callsign.
* **Location**: a short text string (typically your city) shown beside your
  callsign in EchoLink's station list. It is sent on login and on the next
  status update. Leave blank to omit.

Changes save automatically shortly after you stop typing. A password entered
here is saved to the Keychain immediately, before EchoLink validates it.

Below the fields, **Log in** connects using the saved or newly entered password
(replaced by **Log out** or **Cancel** while logged in or logging in). **Clear**
prompts for confirmation, removes the saved password for the current callsign
from the Keychain, and disables **Log in automatically** while leaving the
callsign and location intact.

None of these settings are included in an exported `.astarconfig` file.

### When the login fails

The status line reports login errors directly:

| What you see | What it means |
|---|---|
| *EchoLink said the password is wrong* | The directory rejected the password. Verify it in Settings → EchoLink (use the **Settings…** button under the dial row) and click **Log In Again**. |
| *EchoLink refused the login ("…"). If you registered recently, your callsign may not be validated yet.* | The directory refused the login for the reason shown in parentheses, most commonly an unvalidated callsign. |
| *Couldn't reach any EchoLink server* | No EchoLink directory server responded. astar retries automatically with increasing delays; click **Cancel** to stop. |
| *The EchoLink password has a character the directory can't take: a line break, or a non-ASCII character such as ¬.* | EchoLink's login protocol does not accept that character, so astar does not send the request. Change your password on EchoLink's site to plain ASCII letters, digits, and punctuation. |

After a login refusal, astar stops retrying until you initiate another login.

## Finding a station

You can type a callsign (`KX7ABC-L`, `*ECHOTEST*`, case-insensitive) or node
number directly into the dial field, or browse the EchoLink directory.

Click the **magnifying glass** beside the dial field to open the **EchoLink
Stations** pane. Click the Back chevron in the top-left corner (or press ⌘[) to
return to the call card. If you are not logged in, the pane displays a notice
with **Log In** or **Open EchoLink Settings…**.

astar fetches the station list on login and refreshes it every 10 minutes. Click
the **Refresh** button (circular arrow) beside the search field to update
immediately; it displays *Refreshed* briefly and updates the list a second or
two later. Directory refreshes are rate-limited to once every 30 seconds;
clicking again within that window displays *Try again in a moment*.

* **Show** filters by station type: **All**, **Favorites** (see
  [Favorites](#favorites)), **People** (computer or phone users), **Links**
  (simplex radio links ending in `-L`), **Repeaters** (ending in `-R`), or
  **Conferences** (multi-station servers, whose callsigns are enclosed in
  asterisks, such as `*ECHOTEST*`).
* **Search** matches any substring of a callsign (case-insensitive) or the
  prefix of a node number. For example, `w1` matches `W1AW` and `KW1X`; `99`
  matches node `9999` and any other node starting with `99`. Pressing Return
  when one match remains selects it and moves focus to **Choose**.

Each row shows the callsign, station description, node number, and a status dot:

| Dot | Meaning |
|---|---|
| Filled green | Free: online and not in a call. |
| Filled orange | Busy: currently in a call. Many stations accept only one connection at a time. |
| Gray ring | Status unknown (not reported by EchoLink). |

Busy and free states are parsed from a tag EchoLink appends to the station
description; stations without that tag display a gray ring. VoiceOver announces
"Free", "Busy", or "Status unknown" for each row.

Select a row and click **Choose**, or double-click the row, to close the pane
and populate the dial field. Selecting a station does not connect until you
click **Connect**.

## Favorites

EchoLink favorites share the same list as your AllStar nodes, reflectors, and
DMR talkgroups. Starred EchoLink stations appear in the **saved-nodes menu**
(the list button beside the dial field) regardless of which network is active;
picking one switches the network picker to EchoLink and fills in the callsign.
See [Favorites and recents](favorites.md).

You can star or unstar a station from three places, all updating the same
favorite:

* the **star beside the dial field** (for the entered station);
* the star at the right edge of each row in the **station browser** (or
  right-click → **Add to Favorites**);
* the star beside the remote station's name **during a call**.

Favorites are stored by EchoLink callsign (case-insensitive) even if you entered
a node number. Starring `9999` in the dial field and starring `*ECHOTEST*` in
the browser refer to the same favorite, and the favorite remains valid if the
station's node number changes. EchoLink node 1234 and AllStar node 1234 are
stored separately.

In the station browser, select **Favorites** under **Show** to display only
starred stations:

* **Online**: displayed normally with a green or orange status dot and
  selectable.
* **Offline**: remains listed but grayed out with *Not online* below the
  callsign. It cannot be chosen until it returns online on a subsequent list
  refresh.

The footer displays a summary count such as *4 favorites, 3 online*.

Favorites persist across restarts and appear with an *ECHO* tag in **Settings →
Favorites**, where you can rename them. Exporting a configuration (Settings →
**Backup** → **Export…**; see [Audio configs](configs.md#export)) includes
favorites under **Node directory**. Importing merges favorites into the existing
list without removing any.

With VoiceOver, starred rows announce "favorite" after the station details, and
row actions (VoiceOver-Command-Space) include **Add to favorites** or **Remove
from favorites**.

## Calling a station

Enter a station in the dial field (manually, from the station browser, or from
the saved-nodes menu) and click **Connect** or press Return. **Connect** remains
disabled until you are logged in and the field matches a station in the current
EchoLink list. If the station is not found, a message under the field reports
it (for example, *N0CALL isn't in the station list. Check the spelling, or
refresh the list.*) alongside a **Refresh List** button.

While connecting, the call card shows *Calling on EchoLink…*; once connected, it
shows *Connected on EchoLink*. Answered calls are added to **Recents** in the
saved-nodes menu under the station's callsign.

To verify your audio and connection, call **`*ECHOTEST*` (node 9999)**,
EchoLink's test server. Type `9999`, click **Connect**, key up, speak briefly,
and release PTT to hear your audio played back.

Operating controls work the same as on other networks:

* **Push-to-talk** uses your configured UI button, hardware key, or VOX.
* **Transmit timeout**: EchoLink enforces a 10-minute continuous transmit limit
  that cannot be disabled. The talk timer warns beforehand; if reached, the call
  card displays *EchoLink stopped transmitting after 10 minutes of continuous
  talk. Release PTT to talk again.*
* **Meters** show transmit and receive audio levels.

**Disconnect** ends the call while keeping you logged in to the directory.
**Log out** disconnects and signs you out of EchoLink.

astar supports one active call at a time across all networks.

### When a call doesn't start

| What you see | What it means |
|---|---|
| *… isn't in the station list. Check the spelling, or refresh the list.* (under the dial field, with **Connect** disabled) | The station is not in astar's cached list (which may be up to 10 minutes old). Check the spelling or click **Refresh List** and try again. |
| *Couldn't open UDP ports 5198–5199 — is another EchoLink program running?* | EchoLink requires exclusive use of UDP ports 5198 and 5199. Quit any other EchoLink client and try again. |

## Chat and station information

Many EchoLink stations send an informational banner on connect (location,
equipment, or net rules). astar displays this **station information** above the
chat pane.

Below it is the **chat** area with a text field and **Send** button. Sent
messages appear in your accent color alongside replies from the remote station.
Chat history is cleared when you disconnect.

## Voice quality

EchoLink uses the **GSM 06.10** codec (narrowband, ~13 kbps), which gives
EchoLink telephone-grade audio compared to wideband AllStarLink connections.
This codec is fixed by the EchoLink protocol.

Received audio passes through the same **jitter buffer** used for AllStarLink
(see [Jitter buffer](first-run.md#jitter-buffer-leave-it-on)). EchoLink sends
80 ms voice packets; the buffer absorbs arrival jitter within your configured
**Min** and **Max** bounds. If buffered latency grows above what the network
requires, the buffer drops an occasional 20 ms frame to keep delay from
drifting upward on busy repeaters or conferences.

During a call, the status line under the meters reports buffer statistics, such
as `jitter 30 ms · buffer 120 ms · lost 2 · late 0`. **lost** counts packets
that never arrived plus frames dropped to bound latency; **late** counts packets
that arrived after their playback window and were discarded. Small counts over a
long call are normal.

## Things worth knowing

* **One sign-in per callsign.** EchoLink allows only one active login per
  callsign. Close other EchoLink clients (such as a mobile app) signed in with
  the same callsign to avoid repeated disconnects.
* **One station per public IP address.** EchoLink allows one logged-in station
  per public IP address. Do not run two EchoLink clients simultaneously behind
  the same home NAT router.
* **No port forwarding needed.** astar only places outbound calls, which require
  outbound TCP port 5200 and UDP ports 5198–5199 (allowed by default on standard
  home routers).
* **Incoming calls are not accepted.** Your callsign appears in the directory,
  but astar ignores incoming call requests in this version.
* **CGNAT limitations.** Mobile networks and ISPs using carrier-grade NAT can
  block EchoLink audio. EchoLink's Proxy service is not yet supported.
* **Do not share your password.** EchoLink permanently bans accounts for
  password sharing.

## Windows and Linux

The Windows and Linux client is currently paused pending replacement and does
not include EchoLink. EchoLink support is planned for the replacement client.
