---
icon: lucide/star
---

# Favorites and recents

astar keeps saved favorites and recent connections from every network in a single list, accessible regardless of which network is currently selected.

## The saved-nodes menu

Click the list button (three lines and dots) next to the dial field to open a menu with two sections:

* **Favorites**: starred entries, sorted by name.
* **Recents**: the ten most recent connections, newest first. astar records an entry automatically whenever a call is answered.

The menu combines all networks. Each row starts with the network's symbol and ends with its name (for example, *Local hub — 51234 · AllStar* or *Worldwide — freedmr-network-server-freedmr-eu/91/2 · DMR*).

Selecting a row switches the network picker to that row's network and fills the dial field with the full target: a node number, a reflector and module (`XLX836 A`), a DMR network with talkgroup and timeslot, or an EchoLink callsign. Selecting a row does not dial immediately. Review the target and click **Connect** when ready.

Rows for currently unavailable networks appear grayed out with *(not available)* appended. For example, a D-Star favorite appears unavailable while no vocoder dongle is connected and the software vocoder is not enabled.

## Starring a favorite

Click the star beside the dial field to save the current target as a favorite on the selected network. Enter a recognizable name (such as "Local 2m" instead of `51234`) and click **Save**. The star turns yellow. Click it again to remove the favorite; if you have connected to that target before, it remains in Recents.

On EchoLink, favorites are saved under the station's EchoLink callsign even if you entered its node number, so starring `9999` and starring `*ECHOTEST*` refer to the same favorite. Stars in the EchoLink station browser stay synchronized with this menu. See [EchoLink](echolink.md#favorites).

Each network maintains its own namespace. AllStar node `1234` and EchoLink node `1234` are treated as distinct stations, so starring one does not affect the other and both can appear in the menu.

## Settings → Favorites

**Settings → Favorites** lists all favorites across every network. Each row starts with a network tag (*ASL*, *M17*, *DSTAR*, *YSF*, *NXDN*, *DMR*, or *ECHO*), followed by:

* **Name**: edit inline and press Return to rename.
* **Target**: edit inline and press Return to change the destination on the same network. If the target does not match the network's expected format or duplicates another favorite on the same network, the field is outlined in red with the reason shown underneath.
* **Talk timer**: *Default* uses the talk-timer setting at the top of the section, *Custom* sets a per-favorite limit, and *Off* disables the timer for that favorite.
* The trash button deletes the favorite.

Use the bottom row to add an AllStar node by number or as `node@address` (see [Dialing a node at its address](first-run.md#dialing-a-node-at-its-address)). To save a favorite on another network, star it beside the dial field where its target is formatted.

A call dialed as `node@address` inherits the name and talk timer of a favorite saved as the plain node number, so `55553@192.168.1.50` displays as your "Home node" favorite for `55553` and uses its time limit. If a talk timer is set on the `node@address` favorite itself, that setting takes precedence.

## Moving favorites to another Mac

Exporting your configuration (Settings → **Backup** → **Export…**) includes favorites and recents from all networks in the **Node directory** section; see [Audio configs](configs.md#export). Importing on another Mac adds missing entries and updates existing ones, matching by network and target. Imports never delete favorites. Files exported by older versions of astar import as AllStar or M17 entries as originally saved.
