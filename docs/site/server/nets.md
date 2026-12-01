---
icon: lucide/messages-square
---

# Net recordings

[`astar-netrec`](../netrec.md) records scheduled nets to a directory. This page covers how `astar-server` serves that archive: a list of recorded nets, per-session conversation pages with SSTV images and net video, playback controls, and admin deletion. For the page layout itself, see [The recordings page](../netrec.md#the-recordings-page).

## Turning it on

Configure `[netrec]` in `node.toml` to point to the recorder's output directory:

```toml
[netrec]
archive = "/var/lib/astar/netrec"
```

`archive` must match `root` in `netrec.toml`. Restart the node and open `/nets/`. Without `[netrec]`, `/nets/` returns 404. If the directory does not exist yet, the list is empty; the server does not create the directory.

On a single host (such as a VPS), the recorder writes to the directory and the server reads from it with no network connection between them. Ensure the server user has read permissions on the directory.

## Who sees what

Net recordings are served at `/nets/` on the control port, and on the public listener when `[web] public_bind` is configured. Access depends on the caller's authentication status:

| Caller | Public sessions | Private sessions | Delete |
|---|---|---|---|
| Signed out | yes | no | no |
| Signed in | yes | yes | no |
| Signed in as admin | yes | yes | yes |

Session visibility is controlled by the net's `visibility` setting in `netrec.toml`. For signed-out visitors, private sessions return "No such recording" (the same response as a nonexistent session) to avoid disclosing session existence. When sign-in is enabled, the signed-out listing includes a sign-in link.

On the **control port**, standard admin [sign-in rules](admin.md#where-you-sign-in) apply. Loopback requests act as the console admin unless `[control] loopback_login = true`. Builds without the `auth` feature treat all callers on the control port as admins (able to view private sessions and delete). Keep the control port bound to loopback (`127.0.0.1:8730`) and access it remotely via SSH tunnel.

On the **public page**, sign-in is active only when `[web] admin_on_public` is enabled (the default whenever `public_bind` is set). When disabled, the public page has no sign-in: all visitors are treated as signed out, see only public sessions, and see no sign-in link. Private sessions are then accessible only through the control port.

`[web] anonymous_status` applies only to the node status page and does not restrict public nets. Public net sessions remain accessible regardless of `anonymous_status`.

## Deleting

Admins see a **Delete** button on completed sessions. After confirmation, it removes the entire session directory. Deletion is refused for sessions that are still recording, as well as sessions left unclosed after a recorder crash; the latter remain marked as active until `astar-netrec` starts and its crash recovery closes them. Deletion uses the admin routes, requiring admin authentication and passing the standard same-origin check.

Deletion is the only write operation the server performs on the archive directory. All other operations are read-only; `astar-netrec` continues to manage size and age retention.

## What a listener hears

Audio is served from each session's `session.flac` with HTTP byte-range support so browsers fetch only requested ranges. Sessions recorded before `astar-netrec` began writing `my_callsigns` into `session.json` align all entries on the left, since the server does not read the recorder's configuration.

When the recorder generates a [video of the net](../netrec.md#video-of-each-net), the server serves it at `<session-url>/video.mp4` under the same visibility rules (public for public sessions, signed-in users for private sessions), and the session page displays a **Video** button next to Replay.

SSTV images saved in a session's `images/` directory are served under the same rules at `<session-url>/images/<filename>` and displayed inline as described on the [recordings page](../netrec.md#what-a-picture-leaves-in-the-session). Only images referenced in the session log are served.
