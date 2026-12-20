---
icon: lucide/apple
---

# Building the macOS app

The macOS app is a SwiftUI menu-bar client. It requires full Xcode, XcodeGen,
and building the Rust-backed Swift xcframeworks before compiling the app.

Complete [Prerequisites](prerequisites.md#macos) first, and verify that
`xcode-select -p` points to full Xcode.

## The whole build

```bash
git clone https://github.com/rcludwick/astar
cd astar

just xcframework   # (1)!
just run           # (2)!
```

1.  Builds **both** Swift xcframeworks: `AstarStation` (the engine) and
    `AstarSerial` (PTT). This step is required on a fresh checkout.
2.  Runs `xcodegen generate`, builds with `xcodebuild`, and launches the app.

After launch, click the **rainbow asterisk** in the menu bar or the astar icon
in the Dock. (`Show in Dock` in the menu-bar icon's right-click menu toggles the
Dock icon.) The popover footer displays the running version.

## Why `just xcframework` is mandatory

The Swift bindings link against the Rust engine through two xcframeworks:

| Framework | Built from | Lands at |
|---|---|---|
| `astar.xcframework` | `crates/astar-sys` | `bindings/astar-station/` |
| `astarserial.xcframework` | `crates/astar-serial-sys` | `bindings/swift-serial/` |

Both xcframeworks are gitignored because they are large and regenerable, so a
fresh clone cannot build the app until they are generated. `just xcframework`
runs both scripts:

```bash
./bindings/astar-station/build-xcframework.sh
./bindings/swift-serial/build-xcframework.sh
```

!!! warning "Always run both — a stale cache lies"

    Rebuilding only one xcframework leaves the other out of sync, which can
    cause linker errors for existing symbols or silent runtime ABI mismatches.
    Use `just xcframework` so both are rebuilt together.

`just app` and `just run` fail with instructions if either xcframework is
missing rather than falling back. `bindings/astar-station/Package.swift` selects a
`binaryTarget` when the xcframework exists and a `systemLibrary` plus raw `.a`
otherwise, and the app build scripts intentionally reject the fallback path.

Re-run `just xcframework` after any change under `crates/`. The Xcode build does
not detect Rust source changes automatically.

## The Xcode project is generated

`apps/macos/astar.xcodeproj` is not tracked in git. XcodeGen generates it from
`apps/macos/project.yml`:

```bash
just generate     # xcodegen generate, on its own
```

`just app` and `just run` run this step automatically. Always edit `project.yml`
rather than `.xcodeproj`; edits to the generated project are overwritten on the
next build.

The generated project references `bindings/astar-station` and `bindings/swift-serial`
directly within the same repository.

## Everyday recipes

```bash
just run                 # build if needed, then launch (ad-hoc signed)
just run-signed          # the same, signed with your Developer ID
just run --no-build      # relaunch what is already built
just app                 # build only
just app --release       # release configuration
just app --clean         # clean build
just app-test            # AstarCore unit tests (plain SwiftPM, no Xcode project)
```

`just run` signs the app *ad-hoc* using a hash of the built binary. No
certificate is required, but macOS Keychain identifies apps by signature, so
each rebuild appears as a new app and re-prompts before reading saved passwords
(AllStarLink, EchoLink, DMR). Click **Allow** to proceed.

If you have a *Developer ID Application* certificate from a paid Apple Developer
account, use `just run-signed` instead. The signing identity stays consistent
across rebuilds, so clicking **Always Allow** once persists. `just run-signed`
fails rather than falling back to ad-hoc if the certificate is missing; set
`ASTAR_SIGN_IDENTITY` to select a specific identity. `just app` automatically
uses a Developer ID certificate if present in the keychain and falls back to
ad-hoc otherwise.

`just app-test` runs unit tests in `apps/macos/Packages/AstarCore` via SwiftPM
without needing the generated Xcode project.

The Swift serial binding has its own tests, which are **not** included in
`just ci-full`:

```bash
cd bindings/swift-serial && swift test
```

## Formatting

Swift sources are formatted with `swift format` (bundled with Xcode) using
`.swift-format` at the repository root:

```bash
just swift-fmt           # rewrite in place
just swift-fmt-check     # report only; --strict, fails on any finding
```

`swift-fmt-check` is part of `just ci-full`. Run it before pushing changes under
`apps/macos/`.

## A local disk image

```bash
just dmg          # → apps/macos/build/astar.dmg
```

!!! info "What you get depends on your keychain"

    `just dmg` reports which of three signing levels it produced:

    * **ad-hoc** — no Developer ID identity found. Works for transferring to
      another Mac you control, but Gatekeeper blocks it elsewhere until the user
      right-clicks ▸ Open (or runs
      `xattr -dr com.apple.quarantine /Applications/astar.app`).
    * **signed** — a *Developer ID Application* identity was found in the
      keychain. The app receives the hardened runtime, a secure timestamp, and
      the microphone entitlement, but Gatekeeper still reports *Unnotarized
      Developer ID* on other Macs (macOS 10.15+ requires notarization).
    * **signed + notarized** — signed as above, plus an Apple notarization
      ticket stapled to the DMG for offline verification. This matches the
      [published release](https://github.com/rcludwick/astar/releases/latest).

    No developer identity is hardcoded. The signing identity is discovered from
    the keychain (`ASTAR_SIGN_IDENTITY` overrides it), and notarization
    credentials are read from a keychain profile (`ASTAR_NOTARY_PROFILE`,
    default `astar-notary`), configured once with
    `xcrun notarytool store-credentials`. If neither is present, the build
    succeeds with ad-hoc signing.

    `just dmg` builds for the Mac it runs on. `just dmg-intel` builds the
    Intel (`x86_64`) app on an Apple Silicon Mac, into
    `apps/macos/build/intel/astar-intel.dmg`, signed and notarized the same
    way: it rebuilds the engine library with an `x86_64` half
    (`ASTAR_MACOS_X86=1`) and needs `rustup target add x86_64-apple-darwin`.
    Rosetta is needed only to launch the result on the build Mac.

## An experimental build with the vocals vocoder

astar can carry a second voice engine for D-Star and for P25 receive:
Gregg Wonderly's vocals vocoder (see `ci/vocals-overlay.sh` for where it
comes from). It is experimental, and it is not in any release.

```bash
ASTAR_VOCALS=1 just run-signed
```

`ASTAR_VOCALS=1` makes the build download that vocoder's source at one fixed,
pinned commit, build it into the engine, and rebuild the xcframework if the
one on disk was made without it. Without the variable nothing is downloaded and
nothing changes: a plain `just run` or `just xcframework` never touches the
network for it. While the build runs, `Cargo.lock` temporarily names the
download; the script puts the committed one back when it finishes, so do not
commit from that checkout until it has.

What you get, in Settings → Vocoders:

* **D-Star** has a third choice next to the dongle and the software vocoder,
  "vocals (Gregg Wonderly, experimental)". The dongle stays the default and
  nothing picks vocals for you.
* **P25** has a picker instead of a fixed row: "OP25 IMBE (default)" or
  vocals. The choice only matters when you receive a P25 call.
* Both choices are saved on this Mac, as `vocoder.dstar` and `vocoder.p25`.
  They are not part of an exported `.astarconfig`, so a config moved to a build
  without vocals never asks for it.

A build without vocals handles a saved "vocals" choice safely. D-Star refuses
to connect and says so; P25 uses OP25 IMBE and shows the notice "vocals isn't
in this build; using OP25 IMBE."

The vocoder's source carries no licence yet, so nobody may redistribute it.
That is why `just dmg` refuses to package a build made with `ASTAR_VOCALS=1`,
and why astar-server and astar-netrec never include it (their `node.toml`
accepts `dstar = "vocals"`, but a connect then refuses). It handles D-Star and
P25 Phase 1 only; AMBE+2 modes (DMR, NXDN, System Fusion) stay dongle-only.
`just vocals-check` builds and tests the real vocoder, and
`ci/guard-vocals.sh` keeps the rest of the tree honest.

## Installing your build

There is no installer. Copy the built app to your applications directory:

```bash
ditto apps/macos/build/DD/Build/Products/Debug/astar.app /Applications/astar.app
```

Re-run this command after rebuilding if you launch astar from `/Applications`
instead of using `just run`.

## iOS

`project.yml` defines a multiplatform target, and the xcframeworks include iOS
slices when the iOS targets are installed via `rustup`. No iOS UI has been
implemented; the target only compiles.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `xcodebuild: error: tool 'xcodebuild' requires Xcode` | Command Line Tools selected instead of Xcode | `sudo xcode-select -s /Applications/Xcode.app` |
| Build stops saying an xcframework is missing | Fresh checkout, or `target/` was deleted | `just xcframework` |
| Undefined symbols that exist in the Rust source | One xcframework is stale | Re-run `just xcframework` to rebuild both |
| `xcodegen: command not found` | Missing prerequisite | `brew install xcodegen` |
| App builds and runs, but no menu-bar icon appears | Menu bar is crowded | Look for the rainbow asterisk or clear space in the menu bar. If the Dock icon is also hidden, run `defaults delete com.aj7hr.astar ui.showInDock` to restore it |
| No M17 in the network picker | Settings → Vocoders → M17 is set to **Codec 2 reference (LGPL)**, and this Mac can't load it: no `libcodec2` is installed and the build doesn't link one (for example, built with `ASTAR_CODEC2=runtime`) | Open Settings → Vocoders and choose **astar Codec 2**. M17 comes back at once. To keep the reference instead, install a system library: [Codec 2 reference](prerequisites.md#codec-2-reference-optional) |

## Next steps

* [Hardware](../macos/hardware.md) — USB radio interfaces and PTT wiring.
* [Using astar](../macos/usage.md) — day-to-day operation.
* [Verifying a build](verifying.md) — full verification gates.
