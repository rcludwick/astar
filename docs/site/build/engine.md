---
icon: lucide/cpu
---

# The engine

**astar-lib** is the set of Rust crates under `crates/`. It implements IAX2
framing and session state, audio codecs, audio I/O, PTT backends, the
multi-network station facade, and the C ABI used by front-ends. It has no UI
dependencies and relies only on platform support from `cpal` and `serialport`.

Building requires only a Rust toolchain (plus two development packages on
Linux):

```bash
cargo build --workspace
cargo test  --workspace
```

## The workspace

The repository uses a single Cargo workspace (`resolver = "2"`) with a shared
version (`0.1.13-beta`) and license (`AGPL-3.0-only`) defined in
`[workspace.package]`.

| Crate | What it is |
|---|---|
| `astar-iax-core` | IAX2 frames, session state machine, RFC 5456 conformance |
| `astar-iax` | Link layer and call manager built on `astar-iax-core` |
| `astar-codec` | Audio codecs and jitter buffer: G.711 µ-law/A-law and signed-linear (8/16 kHz) for IAX2, Codec 2 for M17, AMBE via ThumbDV |
| `astar-audio` | Device enumeration, capture/playback, resampling, metering |
| `astar-ptt` | PTT backends: raw USB, tty, CM108 HID |
| `astar-ble-ptt` | Bluetooth LE PTT device table and button state machine (no normal dependencies, no I/O, no clock) |
| `astar-serial-sys` | Serial C ABI |
| `astar-station` | Multi-network station facade driven by clients, including the PTT arbiter |
| `astar-console` | Operating runtime beneath `astar-station` |
| `astar-sys` | Main C ABI (`astar.h`) |
| `astar-server` | Headless node daemon (see [astar-server](server.md)) |
| `astar-cli` | Terminal IAX2 client (register, dial, parrot) |
| `astar-m17` / `astar-dstar` | M17 and D-Star protocol implementations |
| `astar-asl3` | AllStarLink portal and registrar helpers |
| `astar-wireguard` | WireGuard link transport |
| `astar-inspect` | Diagnostic tool with a minimal web view |
| `astar-conformance` | Replay tests against captured wire traffic |

`vendor/ambe-thumbdv` is included in the workspace as a third-party vendored
crate under its own MIT/Apache-2.0 license. Its `Cargo.toml` specifies its own
license and version rather than inheriting `.workspace = true`, so it is not
relicensed as AGPL.

`vendor/codec2` is the unmodified upstream `codec2` crate (the optional Codec 2
reference for M17; astar's own `crates/astar-codec2` is the default), vendored
under `LGPL-2.1-only AND MIT`. It is listed in the workspace `exclude` array so
workspace-wide `fmt` and `clippy` do not touch it, while Cargo still builds it
as a path dependency when `codec2-static` is enabled.

## Scoping a build

The `build`, `test`, and `clippy` recipes forward arguments directly to `cargo`:

```bash
just build -p astar-audio          # one crate
just test  -p astar-server         # one crate's tests
just clippy                        # whole workspace, warnings as errors
cargo build --release -p astar-server  # one crate, optimized
```

The release profile enables thin LTO and a single codegen unit, which increases
compile time and improves runtime performance.

**Build release artifacts one crate at a time with `-p`.** Building the entire
workspace at once (`cargo build --workspace --release` or `just build-release`)
triggers Cargo *feature unification*: any feature enabled by one workspace
member is enabled for every member sharing that dependency. For example, the
`astar-nodebench` test bench enables `astar-station`'s `sstv-tx` feature (the
SSTV picture sender), so a workspace build compiles that code into every crate
depending on `astar-station`, including `astar-server` and the app engine. Using
`-p` resolves features for that single crate only. All shipped artifacts are
built with `-p` (`just xcframework`, `just server-release`), and
`ci/guard-sstv.sh` verifies this invariant. The app's engine is the one shipped
build meant to have the sender, and it asks for `sstv-tx` by name. Workspace
builds remain the right choice for local development (`just build`, `just test`,
`just clippy`).

## Feature flags

Most features are enabled by default. The table below covers off-by-default and
license-sensitive features:

| Feature | Crate | Default | What it does |
|---|---|:--:|---|
| `m17` | `astar-station`, `astar-console` | **on** | M17 client. Pulls `astar-m17` (pure protocol, no extra deps) and enables `codec2-runtime`. |
| `codec2-runtime` | `astar-codec` | **off**¹ | Loads a system `libcodec2` at runtime via `libloading` (`dlopen`). No LGPL code is linked. |
| `codec2-static` | `astar-codec` | **off** | Statically links the `codec2` crate. Disabled in all default feature sets because Codec 2 is LGPL-2.1 and MIT. |
| `ambe-hw` | `astar-codec` | **off** | ThumbDV USB vocoder backend. |
| `dstar` | `astar-cli`, `astar-station`, `astar-console` | **off** | D-Star support (pulls in `ambe-hw`). Uses the hardware dongle unless the software vocoder is built and explicitly selected; there is no automatic fallback between them. |
| `dstar` | `astar-sys` | **on** | D-Star over the C ABI, used when generating the Swift bindings. |
| `dstar-soft-ambe` | `astar-codec`, `astar-console`, `astar-station`, `astar-sys`, `astar-server` | **off**² | Software D-Star vocoder (Bruce Perens' AMBE 3600×2400, vendored at `vendor/ham-digital-modes-ambe`, LGPL-3.0-or-later). Applies to D-Star only; System Fusion, NXDN, and DMR use AMBE+2 and require a dongle. Must be selected explicitly by the operator. |
| `sstv-tx` | `astar-station`, `astar-sys` | **off**³ | Sends SSTV pictures on AllStarLink and EchoLink calls. Keys the transmitter, so a new `Station` refuses to send until `set_picture_sending_allowed(true)` is called. Without the feature, the `iax_station_picture_*` C functions still exist and return `IAX_ERR_UNSUPPORTED`. |

¹ Off in `astar-codec` itself, but enabled transitively by the default `m17`
feature in `astar-station` and `astar-console`.

² Off in default `cargo build` so LGPL code is not linked unintentionally.
Enabled in shipped builds: `just xcframework` (opt out with
`ASTAR_DSTAR_SOFT_AMBE=0`) and `astar-server`'s `release` feature set.
`ci/guard-dstar-soft-ambe.sh` checks both configurations.

³ Enabled in one shipped build, the app's engine: `just xcframework` (opt out
with `ASTAR_SSTV_TX=0`). `astar-server`, `astar-netrec`, `astar-cli`, and the
Windows/Linux client never enable it, and `ci/guard-sstv.sh` checks that.

!!! warning "`astar-sys` turns D-Star on for the whole workspace build"

    Because Cargo unifies features across workspace builds and `astar-sys`
    enables `dstar` by default, `cargo build --workspace` compiles D-Star into
    every crate that supports it, including `astar-server`. Without a trusted
    dongle attached, this only runs serial-port enumeration every 500 ms;
    `dstar_available` reports `false` and D-Star calls fail cleanly. Keep this
    in mind when inspecting workspace dependency trees.

Check resolved dependencies per crate with `cargo tree`:

```bash
cargo tree -p astar-cli                    # no ambe-* crates
cargo tree -p astar-cli --features dstar   # ambe-thumbdv present
```

## Testing

```bash
just test                      # the whole workspace
just dstar-test                # the hardware-free half of the D-Star suites
```

Hardware-touching tests skip by default and print the reason to stderr, so the
suite passes with no hardware connected. They run only when
`IAX_THUMBDV_TESTS=1` is set explicitly.

!!! danger "Do not arm the hardware suites casually"

    `IAX_THUMBDV_TESTS=1` and `just dstar-test-hw` open serial ports. If a USB
    radio interface is attached, opening its tty asserts RTS, which keys the
    transmitter. Only one process may hold a ThumbDV at a time, so no other test
    run or tool (such as `dstar-listen`) may run concurrently.

    Tests must not contact addresses outside `127.0.0.1`. `just guards` fails if
    any hardware or live-network test opt-in is set in the environment.

## Push-to-talk in the engine

All transmit state decisions live in the engine, not in clients.

**The arbiter.** `astar-station`'s `PttArbiter` sits between all keying sources
and the console session. Sources are `Manual` (on-screen button and Space),
`Vox`, `Serial`, `Bluetooth`, `Legacy` (`Station::set_ptt`, used by
`astar-server`, the Python binding, the Windows/Linux client, and `dstar-listen`),
and `Picture` (an SSTV picture being sent, which only `Station::send_picture` can
press).
`astar-cli dial` and `parrot` key the IAX2 call manager directly and bypass the
arbiter.

* Transmit is active while at least one held source is unlatched; only state
  transitions reach the console session.
* If the session refuses a press (for example, disconnected or on a receive-only
  network), the press is rolled back and the source is latched until released.
  `Legacy` is the exception: a refused `set_ptt(true)` leaves nothing held or
  latched.
* Releasing a source clears its hold and latch and is never refused.
* `Station::ptt_stop_all` releases every source and latches every held source.
  `set_ptt(false)` performs the same action and also re-arms `Legacy`.
* Ending a call latches all held sources except `Legacy`, which is released so
  `astar-server`'s next `/key` works on the next call.
* `Bluetooth` uses a lease: `ptt_lease_press` sets a TTL (1.5 s from macOS) and
  `ptt_lease_renew` extends it (every 250 ms). Renew never initiates a press.
* While `Picture` holds the key, a press from any other source except `Vox`
  stops the picture and is latched until released. A `Vox` press does nothing.
* The transmit timeout tracks continuous on-air time on the combined state.
  `Station::set_tx_timeout` accepts 60–600 s and keeps the previous value if out
  of range; a new `Station` defaults to 120 s. When the timeout expires, every
  held source is released and latched, including `Legacy`. Timeout and
  `ptt_stop_all` are the only events that latch `Legacy`; afterward,
  `set_ptt(true)` returns `ptt source is latched: release it before keying again`
  until `set_ptt(false)` is called.

**The watchdog.** The `astar-ptt-watch` thread starts on the first press, checks
leases and timeouts every 50 ms, holds only weak references, and exits when the
`Station` drops. Lock order is always arbiter first, then session.

**`astar-ble-ptt`.** Contains the device table (currently one entry: the Inrico
B02PTT service and characteristic), advertised-name matching, GATT acceptance,
packet decoding, and `ButtonMachine` (a caller-clocked state machine). On link
loss, it latches only if the button was pressed when the link dropped, so an
idle disconnect reconnects ready to key. JSON traces in
`crates/astar-ble-ptt/scenarios/` are replayed by both Rust and Swift tests.
`ci/guard-ble-ptt.sh` (part of `just guards`) ensures the crate has no normal
dependencies and is excluded from `astar-server`'s dependency tree. The
Bluetooth transport itself lives in the client (CoreBluetooth on macOS).

**Over the C ABI.** Exposed via `iax_station_ptt_source`,
`iax_station_ptt_stop_all`, `iax_station_ptt_lease_press`,
`iax_station_ptt_lease_renew`, and `iax_station_set_tx_timeout_ms`. The timeout
setter returns `IAX_ERR_INVALID` for values below 60,000 ms (including 0) or
above 600,000 ms and preserves the previous value, so bindings cannot disable
the timeout. `IaxState` snapshots include the `ptt_*` fields, and `iax_bleptt_*`
exposes the state machine and device table. The Python binding exposes
`Station.ptt_source`, `ptt_stop_all`, `ptt_lease_press`, `ptt_lease_renew`, and
`set_tx_timeout_ms`.

`just mutants-ble-ptt` runs mutation testing against `astar-ble-ptt` and the
arbiter. It expects zero survivors and is excluded from `just ci` due to runtime.

## The C ABI and the bindings

`astar-sys` and `astar-serial-sys` expose the engine as a C library from which
the Swift and Python bindings are generated. The headers
(`crates/astar-sys/include/astar.h` and
`crates/astar-serial-sys/include/astarserial.h`) are **committed** and must
match the current Rust source:

```bash
just cbindgen        # regenerate + fail on drift; part of just ci
```

Run `just cbindgen` after modifying any `extern "C"` function, `#[repr(C)]`
type, or their doc comments (which `cbindgen` copies into the header). If drift
is detected, the command prints the exact command to update the headers.

To verify the C ABI and Python bindings end to end:

```bash
just ffi-example     # build the cdylib/staticlib, compile and link the C example
just python          # offline Python ctypes smoke test
```

The Swift bindings are covered in [The macOS app](macos-app.md).

## Next steps

* [The macOS app](macos-app.md) · [The Windows / Linux client](clients.md) ·
  [astar-server](server.md)
* [Verifying a build](verifying.md) — verification gates.
