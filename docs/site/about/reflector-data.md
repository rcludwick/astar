---
icon: lucide/database
---

# Reflector data

astar's reflector list comes from **hamcall-db**, a static JSON directory of
digital-voice reflectors that requires no API token or account. This page
documents the data sources, required attribution, and how astar consumes the
directory.

!!! note "Current status"

    The endpoints under [Where the data comes from](#where-the-data-comes-from)
    are live: the files are built nightly and publicly fetchable.

    The macOS app ships with a bundled snapshot, syncs on its configured
    schedule (with a manual sync button in Settings), caches the directory on
    disk, and resolves reflector names before address parsers run. D-Star and
    System Fusion are both supported in the app on a DVMEGA DVstick 30 or
    ThumbDV / DV3000 dongle. Networks the app cannot yet dial (such as DMR) are
    still listed and counted. `astar-server` carries its own small M17 snapshot,
    described below.

## Where the data comes from

hamcall-db aggregates upstream reflector registries on a schedule and publishes
static files on a CDN:

| Endpoint | What it is |
|---|---|
| `https://rcludwick.github.io/hamcall-db/api/v1/reflectors.json` | Every reflector on every covered network. The primary endpoint. |
| `https://rcludwick.github.io/hamcall-db/api/v1/reflectors/{network}.json` | A single network's reflectors, so a client that uses only one network does not need to download the full directory. |
| `https://rcludwick.github.io/hamcall-db/api/v1/index.json` | Manifest listing available networks, row counts, and freshness timestamps. |

Current coverage includes **D-Star, M17, YSF, NXDN, P25, and URF**. The
directory is not astar-specific, so networks astar does not dial are still
included rather than filtered out.

Keeping API credentials upstream means clients do not embed registry tokens
(which upstream terms prohibit). Fetching static files allows **astar to operate
with no token, no account, and no per-user registration**, avoids rate limiting,
and works from a local cache when offline.

## Attribution

The directory is licensed **CC BY 4.0**, which requires attribution. Both lines
below must appear wherever astar presents the data and are displayed directly in
the app:

> Reflector data provided by DVRef — <https://dvref.com/>

> XLX reflector data from the XLX registry maintained by Luc Engelmann, LX1IQ

DVRef covers M17, YSF, NXDN, P25, URF, and XRF; the XLX registry is the primary
source for D-Star reflectors.

## The node's bundled M17 snapshot

`astar-server` bundles a dated copy of the M17 section of this directory at
`crates/astar-server/data/m17-reflectors.json`. It is compiled into the binary
and used only when `directory = "bundled"` is set under `[m17]` in `node.toml`
(see [Configuration](../server/configuration.md)), allowing `/dial m17` to
resolve reflector names without network fetches. `ci/fetch-m17-reflectors.sh`
regenerates this file from the primary endpoint, keeping only each reflector's
name, host, port, and module list.

The file retains the directory's license, source URL, and attribution text
verbatim. While a monitor is active, `GET /status` reports the snapshot date in
`m17.directory_generated`. Because M17 rows come from DVRef, the applicable
attribution is:

> Reflector data provided by DVRef — <https://dvref.com/>

## How astar will use it

!!! info "Planned — see `docs/app/design/reflector-directory.md` in the repository for the full design"

    This section records the directory's refresh policy and design constraints.

**Caching and refresh.** Each file carries a `client_refresh_days` field
(currently **7**). Clients cache the directory for that interval and read the
value from the data rather than hard-coding it, so publisher cadence changes take
effect without a client release. A manual **Sync now** button handles immediate
refreshes; automatic sync **never polls more frequently than
`client_refresh_days`**. Reflector addresses change infrequently, so limiting
polling avoids unnecessary bandwidth on volunteer-run infrastructure.

Refreshes use conditional HTTP requests so an unchanged directory returns `304`
without re-downloading, and a failed sync preserves the last valid cached copy.

**Dialing and browsing.** The directory resolves reflector names to host, port,
and callsign locally with no network round-trip at dial time, and backs the
searchable reflector list in the client.

**Safety boundary.** The directory only resolves names to addresses. Connecting
and keying remain manual operator actions as described in
[On-air safety](safety.md); nothing dials automatically.
