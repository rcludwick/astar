---
icon: lucide/database
---

# The RadioID database

Open **Settings → RadioID database** and you will find one switch, **Sync RadioID database**. It is off until you turn it on.

## What the database is for

Every DMR and NXDN station transmits a number, not a callsign. [RadioID.net](https://radioid.net) keeps the public list that says which number belongs to which operator. With a copy of that list on your Mac, astar will be able to show a name next to the number it hears.

That last part is not built yet. Today the setting only downloads the list and keeps it fresh, so there is nothing to see on the main window. Turning it on now means the list is already there when naming arrives.

## Why it is off by default

RadioID.net's user lists are for non-commercial use only. astar does not ship them and does not share them. When you turn the switch on, your Mac downloads them from RadioID.net itself. A short notice with a link to the site sits under the switch, whether it is on or off, so you can read it before the first download.

## Turning it on

Switch **Sync RadioID database** on. The first download starts at once; you do not have to press anything. While it runs, the **Sync Now** button shows a small spinner.

Once sync is on, these controls appear:

- **Check for updates** shows how often astar looks for a newer copy. Click the button beside it, which shows the current choice, and a list opens with **Daily**, **Weekly** and **Monthly**. Monthly means every 30 days.
- A counts line, such as "1,234 DMR and 567 NXDN operators", or "Nothing downloaded" before the first copy arrives.
- A "Last synced" line, such as "Never synced" or how long ago the last copy arrived.
- **Sync Now**, which downloads again right away.

### How often astar checks

astar looks at the clock when it starts and then once an hour while it runs. Each look does nothing until the interval you chose has passed since the last sync. A Daily setting therefore does not mean a download every hour; it means the first look after a day has gone by.

### Sync Now is limited to once a day

RadioID.net is a free service, so astar will not ask it for the list more than once in 24 hours by hand. After a sync, **Sync Now** is greyed out and a line under "Last synced" says when it opens up again. It is also greyed out while a sync or a removal is already running.

### What the status lines say

After you press Sync Now, a small line reports what happened: "Updated: N operators", "Already up to date" or "Synced less than a day ago".

If a download fails, a line with a warning triangle shows the reason. It is never a pop-up, and the last good copy stays on your Mac. The next check tries again. If only one of the two lists failed, the warning stays until the next sync that fetches both without a failure.

## Turning it off

Switch the setting off and astar stops checking. It keeps the file it already downloaded, so the counts line stays, and turning sync back on later does not have to start from nothing.

## Remove Downloaded Data

To delete the file, press **Remove Downloaded Data**. It appears whenever a copy exists, and it is greyed out while a sync is running. A dialog asks you to confirm. If sync is on, the dialog says that removing also turns sync off, because otherwise astar would download the list again at its next hourly check. Confirm and the file is gone, the counts line goes back to "Nothing downloaded", and sync stays off until you switch it on again, which downloads a fresh copy.

## Where the file lives

The database is one file, `radioid.sqlite3`, in `~/Library/Application Support/astar/`. Nothing else in astar depends on it yet, so deleting it by hand is safe, though **Remove Downloaded Data** is the tidy way.

## It stays on this Mac

This setting belongs to one Mac. An exported `.astarconfig` does not carry it, and importing a config refuses it if one contains it. A config you move to a new Mac therefore arrives with sync off, and the new Mac asks for its own decision about the non-commercial notice.
