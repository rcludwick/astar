---
icon: lucide/hash
---

# Setting up DMR

astar can listen to a talkgroup on a DMR network. It is receive only, and it needs a [vocoder dongle](hardware.md#digital-voice) to hear anything. Before the first connection, **Settings → DMR** needs two things from you: your radio ID and the network's password.

## Your radio ID

DMR identifies a station by number instead of by callsign. Yours comes from [radioid.net](https://radioid.net/), which registers it against your license and is free. Type it into **DMR Radio ID**. One ID works on every DMR network.

## A password for each network

A DMR network is a group of servers run by one organization, and each network issues its own password. For TGIF, it is on the **User Security** page of your TGIF account.

Choose the network in **DMR network**, then type its password into **DMR password**. astar saves it a moment after you stop typing. Passwords are kept in your Mac's Keychain, one per network, and are never part of an exported config. **Remove password for …** deletes the one for the chosen network.

The password box is always empty when you come back to it, because astar never shows a saved password. *Re-enter to change* means one is saved.

## Test a password

Once the chosen network has a saved password, a **Test** button appears under it. Click it and astar logs in to the network's server with your radio ID and password, then logs out as soon as the server has answered. It joins no talkgroup, plays no sound, and works without a dongle attached.

!!! warning "A hotspot using the same ID may be disconnected"

    Many networks allow one login per radio ID. If your hotspot is logged in to the same network with the same ID, the test may disconnect it.

| Result | What it means |
| --- | --- |
| **Login accepted** | The radio ID and password are right. |
| **Wrong password for this network** | The server knows the ID and refused the password. Check you chose the right network, then enter the password again. |
| **This network refused your radio ID** | The server turned the ID away before asking for a password. Check the number. If the ID is new, the network may not have it yet. |
| **No answer from the server** | Nothing came back within a few seconds. The server may be down, or a firewall may be blocking it. |
| **The server closed the login** | The server said it is closing. Try again later. |
| **Couldn't reach the server** | The server's name could not be looked up, or your Mac is offline. |
| **Finish the call first, then test.** | A call is up or being dialed. Hang up, then test. |
| **A test is still running. Try again in a moment.** | An earlier test hasn't finished, for instance because you closed the DMR section and opened it again while it ran. It usually ends within ten seconds. |

The button is off while the radio ID is missing or too large to be a DMR ID. It is also off for a network whose server address astar doesn't know. Hover over it to see which. A call can't be started until a running test has finished. If you press **Connect** before then, astar says a test is still running. If you press the PTT-M600's PTT key to dial, astar speaks the same message, and it neither dials nor transmits.

If a network has several servers, astar tests the first one in the [reflector directory](reflectors.md), sorted by name. TGIF isn't in the directory, so astar uses `tgif.network`, port 62031.

If you change the network, the password or the radio ID while a test is running, astar drops its result.
