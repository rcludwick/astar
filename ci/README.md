# ci/ — pipeline helpers and runner prerequisites

The working pipeline is [`../.github/workflows/ci.yml`](../.github/workflows/ci.yml),
which runs on the self-hosted IONOS box and is **`workflow_dispatch`-only** —
see [Running CI](#running-ci) below. [`../.gitlab-ci.yml`](../.gitlab-ci.yml)
describes the same gates for a GitLab runner that has never been registered;
it is a design, not a running system.

This directory holds the scripts both call, plus the operational facts behind
them.

| script | purpose |
| --- | --- |
| `guard-safety-env.sh` | Hard-fails if any hardware / live-network opt-in is armed. Runs before every compiling job. |
| `guard-no-git-deps.sh` | The repo has no git dependencies; `ambe-thumbdv` and `codec2` are vendored with their licences and must stay. |
| `guard-distribution-claims.sh` | astar has never been released — fails on any invented install channel. |
| `guard-test-defaults.sh` | Tests and picture checks make their preferences suites as paths in the temporary folder (`ScratchSuite`), so they leave no files in `~/Library/Preferences`. Part of `just ci`. |
| `guard-spdx-headers.sh` | Every first-party `.rs` / `.swift` / `.sh` / `.py` file carries the `AGPL-3.0-only` SPDX header the README and the docs site promise. `vendor/` and the vendored C libiax2 are exempt — different licences. |
| `guard-binding-path.sh` | The engine's Swift binding lives in `bindings/astar-station`. Fails if the binding's old folder name (the one before the rename to `astar-station`) comes back, or any tracked file names it; the changelog and the two backlogs may still quote it. Part of `just ci`. |
| `feature-matrix.sh` | Builds the feature combinations `just ci` never sees: clippy per crate with `--all-features` and with each feature alone, full tests for astar-cli, astar-console and astar-server under `--all-features` and without `stream`, and astar-server's `release` set. `just feature-matrix`; its own CI job. Not in `just ci` (several times as long). Exclusions and reasons are in the script header. |
| `fetch-m17-reflectors.sh` | Regenerates astar-server's bundled M17 reflector snapshot (`crates/astar-server/data/m17-reflectors.json`) from hamcall-db, or from a local copy of the feed. Validates every row before writing; CC BY 4.0 attribution travels in the file. |
| `build-docs.sh` | Builds the Zensical site (`docs/site` → `docs/.site`) with `--strict`. Shared by GitLab and the dormant Pages workflow. |
| `release.sh` | Cuts a release as far as `origin`: preconditions, the version bump in all five homes, the reflector snapshot, the four gates, commit + tag + push. `just release <version>`; `--dry-run` rehearses it read-only, touching nothing but remote-tracking refs. |
| `publish.sh` | The deliberate second step — push to `public` and create the GitHub release with the notarized DMG. `just publish <version>`, and only when Rob says so. |
| `test_release_sh.sh` | Tests `release.sh` against a throwaway repo. Hermetic, ~1 s, part of `just ci`. |
| `test_publish_sh.sh` | Tests `publish.sh` the same way, with `gh` / `spctl` / `stapler` stubbed on PATH and bare repos for `origin` and `public`. |

The release flow, including how to recover from a failed gate, is
[`../docs/RELEASING.md`](../docs/RELEASING.md).

Each script is runnable by hand from the repo root and prints a one-line
success message, so you can reproduce a red pipeline locally in seconds.

## Read this first: the pipeline is not live yet

`.gitlab-ci.yml` targets a GitLab runner on the IONOS box. **No such runner is
registered and no GitLab project for astar exists.** What is deployed on
`192.0.2.20` today is a fleet of self-hosted *GitHub Actions* runners,
managed as code in `rcludwick/gh-runners` (Ansible, rootless podman, one
container per runner). There is no `gitlab-runner` binary on the box, no
gitlab.com remote on any repo, and no `glab` CLI on the workstation.

The tags in the pipeline mirror the real Actions labels so both name the same
machines, but they are **registration requirements, not discovered facts**.

### To make the Linux half real

1. Create the GitLab project and push this repo to it.
2. On `192.0.2.20`, install `gitlab-runner` and register it with the
   **`shell` executor** — not `docker`. The box runs rootless podman with no
   Docker daemon, and 3.8 GB of RAM makes per-job image pulls painful:

   ```console
   $ gitlab-runner register \
       --url https://gitlab.com/ \
       --executor shell \
       --tag-list "ionos,linux,x64" \
       --description "ionos-astar-1"
   ```

3. Give the runner's service user the toolchain below. Jobs install nothing.

### What the runner image / host must carry

The GitHub Actions fleet bakes its dependencies into `runner/Containerfile` and
its workflows install nothing; keep that discipline here. Adding a dependency
is an infrastructure change, not a pipeline change.

* `build-essential`, `pkg-config`
* `libasound2-dev` (cpal/ALSA), `libudev-dev` (serialport)
* `python3`, `python3-venv`, `python3-pip`
* rustup **stable** with `rustfmt` + `clippy` (workspace MSRV is 1.89)
* `git`, `ripgrep`
* For `gui-linux`: `xvfb`, `libxcursor1`, `libxrandr2`, `libxi6`,
  `libxkbcommon-x11-0`, `libxcb-shape0`, `libxcb-xfixes0`, `libxcb-shm0`,
  `fontconfig`, `fonts-dejavu-core`

`just` is **not** installed and the pipeline does not use it — recipes are
spelled out as cargo invocations. Keep the two in step by hand.

Network access is needed for `cargo install cbindgen` and
`cargo install cargo-nextest` (once each, then cached in the persistent
`CARGO_HOME`) and for the one `pip install` in the docs build.
Everything else is `--locked --offline`-clean because the tree has no git
dependencies.

## The macOS hole, stated plainly

The SwiftUI app, the Swift bindings, `swift format`, and the cargo-xwin Windows
cross-build all need macOS with a full Xcode. The IONOS box is Debian on
x86-64: wrong OS, wrong arch, no Swift toolchain.

Rob's Mac hosts self-hosted *GitHub Actions* runners (`mac-astar-1`,
`mac-iaxclient-rs-1`, Xcode 26.6, Apple Silicon). It hosts no gitlab-runner, so
**nothing answers the `macos, arm64` tags.**

The `macos` stage jobs are therefore `when: manual` + `allow_failure: true`.
They are a visible hole in the pipeline, not coverage. Triggering one before a
runner exists leaves it pending, which is the honest result.

**Until a Mac runner is registered, the Swift side is gated by hand:** run
`just ci-full` on the Mac before merging anything under `apps/macos/`,
`bindings/astar-station/`, or `bindings/swift-serial/`.

For anything under `apps/macos/`, also run `just app-shots-check`. It builds
the Debug app and draws every screen offscreen (no window on screen, no
device, no network, none of the real preferences or Keychain items), then
fails on any picture that differs from the reference set, any picture missing
or added, or any *change check* where a screen did not follow its model. Draw
the reference set once per branch, before changing anything, with
`just app-shots-baseline`; it lives in `apps/macos/build/shots/` and is never
committed. Only the six graph and banner pictures named in
`apps/macos/Tools/shots-tolerance.json` may differ, by a few pixels of
anti-aliasing; difference images land in `apps/macos/build/shots/current/diff/`.

To close the hole: `gitlab-runner register --executor shell --tag-list
"macos,arm64"` on the Mac, as a launchd service under Rob's user so it inherits
the Xcode toolchain. Then flip those jobs from `when: manual` to the default.

There is no Windows runner anywhere in the estate and nothing plans one.

## Docs publishing

The config is `zensical.toml` at the repo root: `docs_dir = docs/site` (the
published pages) and `site_dir = docs/.site` (build output, gitignored).
`build-docs.sh` reads `site_dir` back out of the config instead of hard-coding
it, so moving the output cannot silently make CI verify the wrong directory.
The build runs `--strict`, so a broken link or a nav entry pointing at a
missing page fails.

The GitLab `docs-site` job **builds** the site on every push. It does not
publish. Publishing goes to GitHub Pages via
[`../.github/workflows/docs-pages.yml`](../.github/workflows/docs-pages.yml).
Both call `ci/build-docs.sh`, so the verified site and the published site are
built by identical code.

That workflow is **`workflow_dispatch` only — it does not fire on push.** After
changing anything under `docs/site/`, publish by hand:

```console
$ gh workflow run docs-pages.yml --ref main
```

It builds with `--strict`, so a broken link fails the publish instead of
shipping a half-built site. Pages is already configured (Settings → Pages →
Source = "GitHub Actions"); the site is live at
<https://rcludwick.github.io/astar/>. `site_url` in `zensical.toml` carries the
`/astar/` project sub-path Pages serves from — a repository rename has to move
with it or instant navigation and the 404 page resolve against the wrong
origin.

### Nothing was carried over from the pre-merge workflows

The old `astar` and `iaxclient-rs` workflows were built around two separate
private repos and are now actively wrong: the cross-repo checkouts
(`CROSS_REPO_TOKEN`), the `repository_dispatch` fan-out (`DISPATCH_TOKEN`,
`iaxclient-rs-updated`), and every crate and path name in them died with the
merge. `ci.yml` was written fresh rather than salvaged.

## Running CI

CI runs in the **private** repo — see
[Two repositories](#two-repositories-and-which-one-ci-belongs-to). From a
checkout whose `origin` is `astar-private`:

```console
$ gh workflow run ci.yml -R rcludwick/astar-private                   # everything
$ gh workflow run ci.yml -R rcludwick/astar-private -f run_gui=false  # skip the Iced job
$ gh run watch -R rcludwick/astar-private
```

**It never runs by itself.** `ci.yml` has a single trigger,
`workflow_dispatch`, so a job starts when a human asks for one and at no other
time — not on push, not on a pull request, not on a schedule.

Four jobs, all on `[self-hosted, ionos]`:

| job | what it is | ~budget |
| --- | --- | --- |
| `guards` | the four scripts above | 10 min |
| `rust` | `fmt --check`, `clippy -D warnings`, `cargo test --workspace --all-targets`, C-header drift | 45 min |
| `docs` | `build-docs.sh`, i.e. the site with `--strict` | 15 min |
| `gui-linux` | builds and tests `astar-gui`, then renders `--shot idle` under Xvfb and uploads the PNG | 60 min |

`gui-linux` is skippable with `-f run_gui=false`: iced/wgpu is the heaviest
thing in the tree and the box has 4 cores and 3 GB of RAM. That is also why the
job pins `CARGO_BUILD_JOBS=2` — unbounded codegen parallelism OOMs the linker
there.

The runner image carries the toolchain (`rcludwick/gh-runners`,
`runner/Containerfile`), so jobs install nothing except `cbindgen`, which is
pinned to the version the drift check expects, and `cargo-nextest`, which the
`rust` job's test step runs with `--profile ci` (four tests at a time; see
`.config/nextest.toml`). Both are cached in the container's `CARGO_HOME`
after the first run. Baking nextest into the image would save that first
build. The X11 runtime libraries and `xvfb` that
`gui-linux` needs were added to that image for this pipeline; the list mirrors
`apps/gui/check-linux.sh`, and the two must stay in step.

**`just` is deliberately not installed on the box**, so `ci.yml` spells the
recipes out as cargo invocations. Keep them in step with the justfile by hand.

If GitLab Pages is ever preferred instead, rename `docs-site` to `pages` and
publish the output as a `public/` artifact. That is the whole change.

## Two repositories, and which one CI belongs to

astar lives in two places, and the split is what makes self-hosted CI safe:

| | | |
| --- | --- | --- |
| `rcludwick/astar-private` | **private** | development happens here; CI runs here; `origin` |
| `rcludwick/astar` | **public** | release target, merged to from private; `public` |

**A self-hosted runner must never be attached to a public repo.** Any pull
request author would get arbitrary code execution on the IONOS build box and,
for the macOS runners, on Rob's personal Mac. Both `gh-runners` READMEs say so
in bold, and this repository went public on 2026-08-11, so it is not a
hypothetical.

The private development repo resolves that: there are no outside contributors
to defend against, only people who already have access, so the runner can live
there and do real work. The public repo gets no self-hosted runner, ever.
Verify:

```console
$ gh api repos/rcludwick/astar/actions/runners --jq .total_count   # must be 0
```

Both workflow files exist in both repositories, because a release merge copies
everything. Each is guarded on `github.repository` so it only does work where
it belongs — `ci.yml` in private, `docs-pages.yml` in public — and reports a
clean skip in the other. Without those guards, `runs-on: [self-hosted, ionos]`
in the public repo would queue forever against a runner that does not exist,
which reads as a hung box rather than a misconfiguration.

The macOS and Swift gates are still run by hand on a Mac (`just ci-full`), in
either repository. No runner anywhere covers them.

## Never in CI, under any trigger

* `IAX_THUMBDV_TESTS=1`, `just dstar-test-hw`, `just ci-hw` — no runner has a
  dongle, and arming it on the Mac would open serial ports on a machine with a
  transmitter interface attached. `astar-sys` defaults to the `dstar` feature,
  so those tests are compiled into a plain `cargo test --workspace`; only the
  env var keeps them asleep. That is why `guard-safety-env.sh` exists.
* `IAX_PORTAL_LIVE=1` with `ASL_USER` / `ASL_PASS` / `ASL_NODE` — hits the real
  AllStarLink portal and would put credentials in a CI environment.
* `IAX_PARROT_LIVE=1` — dials live AllStar node 55553.
* `IAX_THUMBDV_PORT` — a pin that narrows the FTDI scan. It has no purpose in
  CI and no business being set there.
* Anything that runs `astar-server` against a non-loopback bind, or
  `dstar-listen` against a real reflector.

Never transmit on the air autonomously. Rob is the only one who keys on air.
