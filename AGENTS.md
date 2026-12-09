# astar

Native multi-network ham-radio client and node: AllStarLink (IAX2), M17, and
D-Star. One cargo workspace, one git history. AGPL-3.0-only throughout, except
the two vendored islands: `vendor/ambe-thumbdv` (MIT/Apache-2.0) and
`vendor/codec2` (LGPL-2.1-only AND MIT).

Design polish is a first-class requirement: astar should be pretty and easy to
use, not just functional.

## Two remotes — check before you push

| remote | repository | |
| --- | --- | --- |
| `origin` | `rcludwick/astar-private` | **private.** Development happens here. Push here. CI runs here. |
| `public` | `rcludwick/astar` | **public.** The release target — Rob merges to it deliberately. |

Everyday work goes to `origin`. **Publishing is Rob's call, not a step in a
task**: never `git push public` unless he asks for it in those words. Both
repos share one history, so a release is a fast-forward.

Consequences worth knowing:

* The self-hosted IONOS runner is attached to the **private** repo only. A
  self-hosted runner on a public repo would hand any fork's pull request
  arbitrary code execution on that box. Both workflow files exist in both
  repos and are guarded on `github.repository`, so each is inert in the wrong
  one — `ci.yml` works only in private, `docs-pages.yml` only in public.
* Anything committed to `origin` is still *going* to be public eventually.
  Secrets, node numbers and personal addresses do not belong in either.

## Layout

```
crates/          astar-lib — the engine (protocol, codecs, audio, PTT, station
                 facade, C ABI). No UI. Includes crates/astar-server, the node
                 daemon.
bindings/        The engine's own bindings: astar-station (AstarStation),
                 swift-serial (AstarSerial), python.
apps/macos/      The SwiftUI app (macOS menu-bar; iOS targeted).
apps/gui/        The Iced client for Windows/Linux (crate astar-gui).
vendor/          ambe-thumbdv — the ThumbDV vocoder driver, MIT/Apache island.
                 codec2 — the M17 voice codec (pure Rust), LGPL-2.1/MIT island.
docs/            Engine docs + docs/app/ for the app's own backlog/design.
```

**Fat core, thin views.** All protocol/audio/PTT logic lives in `crates/`. The
macOS and Iced clients are views over the same engine; every feature ships on
all platforms with per-platform native UI, same look and feel.

## Build / test / run

```
just ci          # fmt + clippy + test + C-header drift.  Must be green.
just xcframework # builds BOTH Swift xcframeworks — always both; a stale cache
                 # lies. Required once on a fresh checkout/worktree.
just app         # build the macOS app        just run   # build + launch
just app-test    # AstarCore SwiftPM tests    just dmg   # local .dmg
just app-shots-baseline # draw every app screen offscreen, the reference
just app-shots-check    # redraw and fail on any picture that changed
just gui-linux / just gui-windows             # Iced client cross-checks
just dstar-test  # hardware-free D-Star half
```

There is no vendoring step and no sibling repo any more: `apps/macos/project.yml`
points straight at `bindings/astar-station` and `bindings/swift-serial`. A fresh worktree
just runs `just xcframework` — no symlinks, and the old "never `git add -A`"
landmine is gone.

`bindings/astar-station/Package.swift` picks its linking path by whether the xcframework
is on disk (binaryTarget if present, systemLibrary + raw `.a` if not). The app's
build scripts hard-fail when it is missing rather than dropping to that fallback
silently.

After changing any `extern "C"` fn / `#[repr(C)]` type, run `just cbindgen`; the
committed `astar.h` / `astarserial.h` must not drift.

## Safety rules — these are load-bearing

* **Never transmit on the air autonomously.** Connecting to live nodes and
  keying PTT are Rob's manual actions. Agents observe and measure only. No test
  may transmit anywhere except `127.0.0.1`.
* **`IAX_THUMBDV_PORT` narrows, never replaces, the FTDI VID/PID scan**
  (`thumbdv_candidate_ports_from` in `crates/astar-codec/src/ambe.rs`). Pointing
  the opener at a USB radio interface's tty asserts RTS and keys a transmitter.
  The tests that pin this behaviour must keep passing.
* **`astar-server` exposes remote keying** (`POST /key`). Its `NodeCommand::Key`
  handler refuses while the snapshot reports `dstar_active`
  (`key_refusal` in `crates/astar-server/src/controller.rs`). That guard stays.
* **Secrets** (node secret, portal pass) are connect/init in-args ONLY: never
  stored on a Station, never in snapshots/events/errors, never logged.
* Hardware-gated suites (`IAX_THUMBDV_TESTS=1`) are never run by an agent.

## D-Star / AMBE

D-Star is hardware-only: the ThumbDV / DV3000 dongle via `vendor/ambe-thumbdv`.
There is **no** software AMBE backend, and none is ever to be added, referenced
or described here — not in code, docs, comments, backlog or commit messages.
The vendored driver is the whole AMBE story. `astar-codec`'s `ambe-hw` feature
is off by default.

`vendor/ambe-thumbdv/Cargo.toml` and `vendor/codec2/Cargo.toml` hard-code
`license`/`version`/`edition`/`repository` (and `codec2` its `authors`) on
purpose. Do not convert them to `.workspace = true` — that would relicense
someone else's MIT/Apache or LGPL code as AGPL. See each one's `VENDORED.md`.
`vendor/codec2` is also in the workspace `exclude`, so fmt/clippy never touch
it: it stays byte-for-byte upstream.

## Distribution reality

Beta releases are published: each is a Developer ID-signed, notarized, stapled
`astar.dmg` on the public repo's releases page (arm64, macOS 14+; the last
release for macOS 13 is 0.1.27-beta), with `astar-intel.dmg`, the same code
built for x86_64, beside it. There is no universal build. There is still
**no** Homebrew tap or cask and no App Store listing. Do not write install instructions that imply otherwise.

`just dmg` reproduces that image. It discovers a "Developer ID Application"
identity in the keychain and notarizes through the `astar-notary` keychain
profile (`ASTAR_SIGN_IDENTITY` / `ASTAR_NOTARY_PROFILE` override both;
`ASTAR_SKIP_NOTARIZE=1` skips the wait). With neither configured it falls back
to an ad-hoc image and says so, so a fresh clone still builds. No signing
identity, team id, or notary credential is stored in this repository.

The only cask astar ever mentions is WCH's CH34x USB serial driver, and it is
now **optional** — see Hardware notes.

## Hardware notes

PTT hardware targets the generic class of USB radio interfaces (serial PTT +
USB audio); the AllScan UCI150 (WCH CH343) is the reference device, not a
special case — don't hard-code it.

**Raw USB is the default transport and needs no driver** (iax-c7e1):
`SerialConfig.transport` defaults to `.usb`, and the three fallback sites — the
binding, `SerialLineSpec+Config`, `SerialSettings` — all inherit that, so a
config with no transport recorded lands on the driver-free path. A config that
names `.tty` still gets `.tty`; nobody is migrated. `testDefaultTransportIsUsb`
pins this, and it matters for more than convenience: opening a USB radio
interface's tty asserts RTS, which is the radio-key line.

The tty path is opt-in, has no UI (only the `serial.transport` default reaches
it), and on macOS needs WCH's driver:
`brew install --cask wch-ch34x-usb-serial-driver`. PTT DEST switch = CTS.

All serial I/O runs on a Rust worker thread: a wedged USB transfer surfaces as
"Serial device error (disabled)", never a UI hang.

Surface audio/PTT config layered: sensible defaults and common controls up
front, advanced device/serial tuning under progressive disclosure. Don't hide
capability the station offers.

## Work tracking

Use the Claude Code task tracker for the current session. The durable backlog is
`docs/BACKLOG.md` (engine) and `docs/app/BACKLOG.md` (clients) — anything that
outlives the session goes there.

**Always use a per-item git worktree for implementation work** — never work
directly on the default branch in the main checkout, which is reserved for
merging and doc commits. Check `git worktree list` first.

## Conventions

* No Claude/AI attribution anywhere — not in commits, merges, PRs, code
  comments, docs, or CI files. Never write "generated by".
* macOS shell quirks: no `timeout` command; zsh chokes on bare `==`/`===`
  arguments; the Bash tool's cwd resets between calls — use absolute paths.
* Apple HIG, SF Symbols, full light/dark, accessibility, instant-feeling
  interactions. Hold all UI work to that bar.
