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

## Choosing a talkgroup

A *talkgroup* is a numbered room on a DMR network. Everyone who joins talkgroup 91, for example, hears the same conversation. You tell astar which room to listen to by typing its number into the **Talkgroup** field in the menu-bar window, and typing the number is always enough.

Next to the field, astar may show a small list button. Click it to pick a talkgroup by name instead of looking its number up.

### Where the names come from

When you pick a server in the window, or open the window with a DMR server already chosen, astar asks the [hamcall-db](../about/reflector-data.md) directory for that network's list of talkgroups, then keeps a copy on your Mac. Each network has its own list and its own copy. astar looks again once the copy is a week old, the next time you pick a server on that network. Most lists come from DVRef and are shared under CC BY 4.0. The credit sits at the bottom of the list, naming whoever publishes it: DVRef for most networks, TGIF Network for TGIF.

A network that publishes no list simply shows no names. The field still works.

### Long lists have a search box

Up to 30 talkgroups, the button opens a plain menu. With more than that, it opens a small window with a search box at the top. Type part of a name, or the first digits of a number, and the list narrows as you type. Click a row and its number goes into the **Talkgroup** field.

### Recently used

The top of the list shows **Recently used**: the last 10 talkgroups you connected with on that network, newest first, with names where the published list has them. They are kept on this Mac only. They are not part of an exported config. Below them, **Talkgroups** shows the network's published list. A talkgroup you used recently is not repeated there.

If you have used talkgroups on a network before but it publishes no list, the button still appears, with just the recent ones.

### When astar fills the field in

Picking a different network can fill the **Talkgroup** field for you:

- If the network publishes exactly one talkgroup, astar types that one in.
- Otherwise, if the field is empty, astar types in the talkgroup you last used on that network.

astar never overwrites a number you typed when the network publishes more than one talkgroup. Picking another server on the same network never changes the field. If the list arrives a moment after you pick, the same rules apply to it, as long as you have not typed in the field since. Once you have typed, astar leaves the number alone.

### Offline

With no connection, astar uses the copy saved on your Mac and shows no error. If it has never fetched a network's list, that network just shows no names until the next time you are online and pick a server.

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
