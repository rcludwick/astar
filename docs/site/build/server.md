---
icon: lucide/server-cog
---

# Building astar-server

`astar-server` is the headless node daemon. It is a standard Cargo binary
designed to run unattended.

!!! info "This page is the build only"

    Daemon behavior, configuration options, and the HTTP + SSE control API are
    documented under [astar-server](../server/index.md), along with current
    limitations and open work.

## Build it

```bash
cargo build --release -p astar-server
```

The binary is written to `target/release/astar-server`. On Linux, install the
two development packages from [Prerequisites](prerequisites.md#linux); on macOS,
only Rust is required. Xcode, Swift, and xcframeworks are not needed.

## Run it

```bash
cp deploy/node.toml.example node.toml    # then edit it
just node                                # astar-server serve --config node.toml
```

Or run the binary directly without `just`:

```bash
astar-server serve --config node.toml    # HTTP + SSE control channel
astar-server tui   --config node.toml    # interactive stdin menu
```

`just node` and `just node-tui` source a local `.env` file before starting, so
`ALLSTAR_NODE` and `ALLSTAR_SECRET` are passed to the process under
`[secrets] source = "env"` without storing them in `node.toml`. With the default
`source = "file"`, the daemon reads `credentials.toml` next to `node.toml` and
does not need `.env`. Under `just node`, that file is `credentials.toml` in the
repository root (where the settings page writes passwords and tokens); it is
listed in `.gitignore` and must stay untracked.

If the specified config file does not exist, `serve` writes a commented template
at that path and continues with safe defaults instead of exiting, preventing
crash loops under `--restart=always`.

!!! danger "Credentials stay out of `node.toml` unless it is private"

    By default, `node.toml` contains no credentials; secrets are loaded from
    `credentials.toml`, environment variables, or a POST to the loopback control
    port. Only `[secrets] source = "config"` reads credentials from `node.toml`,
    in which case the file must be mode `0600`. Secrets are used only as
    connect/init arguments and are never stored on a station, emitted in
    snapshots, events, or errors, or written to logs.

    Keep the HTTP control channel bound to `127.0.0.1`, as it can key a
    transmitter.

## One file: the static release

For server deployments, `astar-server` can be built as a **single static
executable** with no shared library dependencies, no sound-device stack, and no
external packages. LAME, Codec 2, the software D-Star vocoder (all LGPL; see
`LICENSE-EXCEPTIONS.md`), Opus, the TLS stack, and the embedded web UI are
compiled in.

```bash
just server-release                              # x86_64-unknown-linux-musl
just server-release aarch64-unknown-linux-musl   # ARM servers
```

The recipe cross-compiles on the host using `cargo-zigbuild` (requires `zig`,
`cargo-zigbuild`, and `cmake` for the Discord feature's Opus library) and writes
the binary to `target/server-release/<target>/astar-server`. It finishes by
running `ci/check-server-release.sh` to verify that the binary is static and
contains the expected features. Run `astar-server --features` to inspect the
features compiled into a binary.

The `release` feature in `crates/astar-server/Cargo.toml` enables `stream`,
`stream-mp3`, `codec2-static`, `public-tls`, and `discord`. It intentionally
omits `device-audio`: servers run with `[audio] backend = "none"`, and a static
musl binary cannot link ALSA. If a release binary is configured to use a sound
device, it logs a warning once and falls back to `none`.

### Deploying it: one executable, one config

A deployment consists of the binary and `node.toml`:

- **State** (ACME account and certificates, and later the settings store) is
  created at runtime in `state/` beside `node.toml` or in systemd's
  `$STATE_DIRECTORY`.
- **Credentials** can be placed in `node.toml` under `[secrets] source =
  "config"` (`secret` for the node password, `portal`, `discord`, `porkbun_pk`,
  and `porkbun_sk`). Set the file mode to `0600`; the server warns at startup if
  group or others have read access. Environment variables (`source = "env"`) are
  also supported.
- If `node.toml` is missing on first start, the server writes a commented
  template.

The binary can print a hardened systemd unit file:

```bash
astar-server --print-systemd-unit | sudo tee /etc/systemd/system/astar-server.service
sudo install -m 0755 astar-server /usr/local/bin/
sudo install -d -o allstar -g allstar /etc/astar
sudo systemctl enable --now astar-server
```

The unit runs as the `allstar` user with `StateDirectory=astar` and grants only
`CAP_NET_BIND_SERVICE`, allowing the [public page](../server/listening.md) to
bind ports 80 and 443 without root privileges or a port sysctl. No container is
required.

## A container image

`deploy/` contains Containerfiles, a build script, and deployment scripts:

```bash
deploy/build.sh        # just server-release x86_64-unknown-linux-musl
podman build --platform linux/amd64 \
  -t astar-server:smoke -f deploy/Containerfile.app deploy/out
```

`deploy/Containerfile.base` provides the base layer and `Containerfile.app`
layers the static binary on top. `deploy/smoke/` includes a configuration for a
local smoke test without an external server.

`deploy/deploy-vps.sh` and `deploy/ship-base.sh` build, copy, and restart the
service on a target host specified via `ASTAR_VPS=user@host`. They are tailored
to a specific deployment and intended as reference examples rather than
general-purpose tooling.

## Operational notes

`astar-server` listens on **UDP 4569** for inbound IAX2 traffic, so ensure
port forwarding or firewall rules allow it. Keep the HTTP control channel on
loopback.

Registration, answer policy, call limits, caller allowlists, announcements, and
DTMF command execution are all runtime configuration options rather than build
flags. DTMF command execution is **off by default**, because enabling it allows
any connected station to control your links.

## Next steps

* [astar-server](../server/index.md) — overview and current status.
* [Configuration](../server/configuration.md) — `node.toml` reference.
* [Control API](../server/control-api.md) — HTTP and SSE endpoints.
* [The engine](engine.md) — workspace overview.
* [Verifying a build](verifying.md) — verification gates.
