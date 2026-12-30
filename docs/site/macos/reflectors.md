---
icon: lucide/search
---

# Searching the reflector directory

astar includes a searchable directory of digital-voice reflectors covering D-Star, M17, System Fusion, NXDN, DMR, and P25 rooms, including their names, locations, and sponsors. Selecting a result populates the dial field. When logged in to EchoLink, the same search also includes EchoLink stations.

## Opening the search

Select a reflector network (such as M17 or D-Star) in the network picker and click the **magnifying glass** beside the dial field to open the search pane. Click the Back chevron in the top-left corner (or press `⌘[`) to return to the call card.

AllStarLink does not show a magnifying glass because AllStar nodes are not in the reflector directory. On EchoLink, the magnifying glass opens EchoLink's station browser instead; see [EchoLink → Finding a station](echolink.md#finding-a-station).

## Searching

Type in the search field at the top. A reflector matches case-insensitively on its name, number, legacy name, description, country, or sponsor. For example, typing `836` or `XRF836` finds `XLX836`.

The **network filter** sits beside the search field, or under it when the window is narrow. It starts at the network you have selected. Click it and a list opens with the networks present in the directory. Select **All networks** to search across all networks at once. Each result row displays a network label to distinguish mixed results.

Reflectors for networks that astar cannot currently dial (such as P25 in builds without P25 support) still appear grayed out with a line explaining why, keeping the full directory searchable.

## Choosing a reflector

Click a row to select it. Selecting a row does not connect: it fills the dial field, switches the network picker to that row's network, and returns to the call card. Click **Connect** to initiate the call.

On D-Star, reflectors are divided into rooms called **modules** (letters A through Z), and the directory does not indicate which modules are active. After you select a D-Star reflector, astar prompts you to pick a module. The module you last used on that reflector is shown in bold.

## EchoLink stations in the search

While logged in to [EchoLink](echolink.md), search also covers the station list received from EchoLink's directory:

* The network filter adds an **EchoLink** option at the end to filter exclusively to EchoLink stations.
* **All networks** lists EchoLink stations after reflectors, sorted by callsign.
* Stations match when their callsign or location contains the query, or when their node number starts with the query (for example, typing `99` matches `9999` and any other node starting with `99`).
* Each EchoLink row shows the station's callsign, node number, **EchoLink** label, location, and **Free** or **Busy** status.

Selecting an EchoLink station switches the network picker to EchoLink and enters the station's callsign in the dial field (or its node number if the callsign contains a character the dial field cannot accept), matching the behavior of EchoLink's station browser.

EchoLink results track your login state. When EchoLink refreshes its station list, search results update automatically. When you log out, EchoLink rows and the EchoLink filter disappear; if the filter was set to EchoLink, it switches to **All networks**. astar remembers the EchoLink filter selection and restores it when you log back in, unless you manually selected another network in the meantime.

## Keeping the directory current

astar ships with a bundled copy of the reflector directory and refreshes it automatically on the schedule requested by the directory's publisher. **Settings → Reflector directory** displays the age of your local copy and provides a **Sync Now** button. The footer of the search pane shows the match count and credits the directory publisher.
