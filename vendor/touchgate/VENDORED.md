# Vendored: `touchgate`

This directory is a vendored copy of the `touchgate` crate: passkey,
security-key and authenticator-app sign-in, with sessions, invites and an
audit log. It was extracted from astar-server's own `auth` module, and
astar-server's `auth` feature now gets its sign-in from here.

| | |
|---|---|
| Upstream | `git@github.com:rcludwick/touchgate.git` (private) |
| Path upstream | `crates/touchgate` |
| Tag | `v0.1.5` |
| Commit | `49eee531d89fa52ea0d1725b68906b8be2dfce91` (2026-11-20) |
| Licence | AGPL-3.0-or-later |
| Copyright | Rob Ludwick |

## What is vendored, and only that

`crates/touchgate` at the tag: `Cargo.toml`, `src/`, `assets/` and
`tests/fixtures/`. Not the framework adapter `touchgate-axum`, which brings
tokio; `ci/guard-discord-feature.sh` keeps tokio out of astar-server's `auth`
feature, and astar has its own adapter in
`crates/astar-server/src/auth/adapter.rs`.

## The one edit

Upstream's `Cargo.toml` inherits `version`, `edition`, `rust-version`,
`authors`, `license`, `serde_json` and `[lints]` from touchgate's own
workspace. astar's workspace does not have touchgate's values (its `license`
is AGPL-3.0-only), so those keys are written out here with the values
touchgate's workspace gave them at the tag. Nothing else differs from the
tag: `src/`, `assets/` and `tests/` are byte-for-byte upstream.

## How to update

1. Tag the new version in touchgate (`v0.1.x`).
2. From astar's root, replace the copy with the tag's files:

   ```sh
   rm -rf vendor/touchgate/src vendor/touchgate/assets vendor/touchgate/tests
   git -C ~/dev/touchgate archive v0.1.x crates/touchgate \
     | tar -x -C vendor --strip-components=1
   ```

   That overwrites `Cargo.toml` too: redo the edit above, with the values in
   touchgate's root `Cargo.toml` at that tag.
3. Check the copy is the tag:

   ```sh
   git -C ~/dev/touchgate archive v0.1.x crates/touchgate \
     | tar -x -C /tmp/tg --strip-components=1
   diff -r /tmp/tg/touchgate vendor/touchgate   # only Cargo.toml and this file
   ```

4. Update the table above (tag and commit: `git -C ~/dev/touchgate rev-list
   -n1 v0.1.x`), then run `just ci` and `just auth-check`.
