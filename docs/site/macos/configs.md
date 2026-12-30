---
icon: lucide/archive
---

# Audio configs, backup and transfer

astar stores all settings locally on the Mac where it runs, with no account, cloud sync, or central server. This page explains what settings are stored, how to move them to another Mac, and how to share parts of a configuration.

## Audio configs

A **saved config** bundles a complete rig setup for one-click switching: PTT hardware, input and output devices, monitor speaker and volume, mic and speaker gains, compression, noise reduction, VOX, full duplex, and (for serial interfaces such as the UCI150) serial/PTT wiring.

**Each config has one PTT device**: None (on-screen button and Space only), a USB radio interface (AllScan UCI150 or Custom serial), or an Inrico B02PTT Bluetooth button. Select it in Quick settings → Station → **PTT** (which saves immediately to the active config) or on the config's card in Settings. The on-screen button, Space, and VOX work alongside whichever PTT device is selected. See [Bluetooth PTT button](bluetooth-ptt.md#one-ptt-device-per-config).

Configs let you switch between rigs (such as a desk USB radio interface and a portable headset) without re-selecting devices and levels manually.

Manage configs in Settings → **Audio configs**. **System Default** always appears at the top as a standard config, keeping a known-good plain-audio setup one click away. ★ marks the config applied at launch.

!!! tip "Mic profiles follow the device, not the config"

    A mic profile is tied to a specific input device and re-applied automatically whenever that device is selected. Switching configs restores the matching mic profile without storing it inside the config.

## Where it is stored

All preferences are stored in one macOS preferences domain:

```bash
~/Library/Preferences/com.aj7hr.astar.plist
```

**Your AllStarLink account is not stored in this file.** The portal username, node number, and password are kept in the **login Keychain**. They survive a preferences reset and are never included in exports.

To create or restore a raw backup on the same Mac:

```bash
defaults export com.aj7hr.astar ~/astar-backup.plist    # save
defaults import com.aj7hr.astar ~/astar-backup.plist    # restore
```

Quit astar before restoring; a running instance rewrites its preferences on exit and will overwrite the restored file.

A raw plist backup captures the entire local state for restoring the same Mac. To share settings or transfer them to another Mac, use Export instead.

## Export

Open Settings → **Backup** → **Export…** and select which sections to include:

| Section | What travels |
|---|---|
| **Audio configs** | Your rigs and the mic profiles they reference |
| **Node directory** | Favorites and recents, from every network |
| **Audio, serial and sign-in settings** | Devices, gains, VOX, compression, serial and Bluetooth PTT, and the AllStarLink sign-in method |
| **Callsign** | Your M17 callsign |
| **Window and panel state** | Which panels are open, Dock icon, selected network |

Export writes a plain-text JSON file with an `.astarconfig` extension, which you can inspect in any text editor before sharing or importing.

Audio, serial and sign-in settings include the app-wide transmit timeout and the AllStarLink **Sign-in method** (never the account password). A config using a Bluetooth PTT button exports the button model and advertised name (for example, `B02PTT-6522`), but never the local Mac's confirmation. On another Mac, the button arrives unconfirmed and prompts for setup.

!!! warning "Callsign is what makes a file personal"

    Callsign has a switch of its own, so you can leave it off when sharing a rig config with someone else. Also consider whether to include the node directory, which records the nodes you have dialed.

Credentials are **never** exported whatever you turn on. EchoLink settings (password, callsign, location, and **Log in automatically**) are also excluded so a shared file cannot log another user in as you.

## Import

Open Settings → **Backup** → **Import…**, select a file, and choose which sections to import. Only sections present in the file are shown.

**Importing adds and updates; it never deletes.** Existing configs and nodes remain intact, and matching entries are updated in place. Importing the same file twice is a no-op and reports *"Nothing to change — already up to date."*

Partial imports let you bring in someone else's node list without changing your microphone, gains, or serial wiring.

| Section | How a match is decided |
|---|---|
| Audio configs, mic profiles | By id — a config edited elsewhere updates in place and keeps its position |
| Node directory | By **network and target** — the same node is never stored twice, your label and ★ are kept |

After importing, astar summarizes what changed (for example, *"2 configs added, 15 nodes added, 31 settings applied, callsign set."*). Sections you left off are not in the summary.

!!! note "Devices are matched by name"

    Configs record input and output devices by the name macOS reports. If you import onto a Mac that does not have that device, the config keeps the saved name, and astar won't switch to that config until the device is connected. If two connected devices have the same name, astar can't open the one you choose; [Making a mic profile](mic-analyzer.md#making-a-mic-profile) says what to do.

## Config version

Every exported file and the preferences domain record a **config version** (currently `1`).

This allows future versions of astar to migrate older files automatically:

* Adding new fields or sections **does not** increment the version. Older versions ignore unknown fields, and newer versions treat missing fields as unset, keeping files portable across releases.
* The version increments only when existing data would be misread without translation (for example, a renamed setting, changed unit, or reversed meaning).
* Any release that increments the version includes the migration logic. **Version 1 files will continue to import.**

Files exported by a newer version of astar than the one installed are rejected with an error message; update astar and try again.

## Starting over

To reset astar to factory defaults, quit the app and delete the preferences domain:

```bash
defaults delete com.aj7hr.astar
```

Your AllStarLink account remains in the Keychain. Run `defaults export` first if you want a backup before resetting.
