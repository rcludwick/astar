# Additional permissions and notices

`astar-codec2` is licensed **AGPL-3.0-only**; the full text is in [`LICENSE`](LICENSE).
This file records the additional permission granted under section 7 of that
licence.

Nothing here weakens the AGPL for `astar-codec2` itself. If you modify `astar-codec2`
and let other people use it over a network, those users are still entitled to
the source of your modified version.

---

## 1. App Store distribution exception

*Additional permission under GNU AGPL version 3, section 7.*

Rob Ludwick is the sole copyright holder of `astar-codec2`. As that copyright
holder, he grants the following additional permission:

> You may convey `astar-codec2`, or a work based on `astar-codec2`, through Apple's
> App Store or another application-distribution platform, notwithstanding the
> additional restrictions that such a platform's terms of service impose on
> recipients — including restrictions on which devices the work may be run on,
> limits on the number of copies that may be installed, digital rights
> management applied to the conveyed binary, and prohibitions on redistribution
> or reverse engineering.

### Why this exists

The AGPL forbids imposing further restrictions on a recipient's exercise of the
rights it grants. App-store terms impose exactly such restrictions on whoever
downloads the binary — device binding, install limits, DRM. That conflict is
about the terms attached to the *distributed binary*, not about source
availability: `astar-codec2`'s source is public either way. This permission
resolves it for `astar-codec2`'s own code.

### Third-party dependencies

`astar-codec2` has **zero third-party crate dependencies** (Rust `std` only) and
links **no** LGPL or GPL libraries. All code in this repository is original
independent work authored under the copyright above. The first session's
archived harness under `docs/measurements/archive/` is not built and is not
part of the crate.

### Removing it

Under AGPL section 7, a downstream recipient may remove this additional
permission from their own copy or from a modified version. Nobody may add
further restrictions of their own.
