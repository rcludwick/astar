---
icon: lucide/key-round
---

# Signing in

`astar-server` admin pages (the node page, Settings, Discord) can be accessed remotely without an SSH tunnel using a **passkey**, **security key**, or **authenticator app**. Passwords are not used.

Sign-in is included in the standard release binary (`astar-server --features` lists `auth`). Source builds require `--features auth`; without it, the public page's **Admin** link displays SSH tunnel instructions and `astar-server admin` reports that sign-in is not built in.

## Where you sign in

| Endpoint | Sign-in requirement |
|---|---|
| Public page (`https://<your hostname>/admin/`) | Required for all users. Requires HTTPS; until a TLS certificate is issued, the page states that HTTPS is required. |
| Control port (`http://127.0.0.1:8730`) | Not required by default. Requests from loopback are treated as the built-in **console** admin, allowing `curl`, scripts, `astar-server admin`, and credential recovery. Set `[control] loopback_login = true` on shared hosts to require sign-in on loopback as well. Control-port sign-in works only from the host itself or through an SSH tunnel: the connection's peer address must be loopback regardless of the `Host` header. |

Visiting `/admin` on the public page redirects to sign-in and then returns you to the requested page. Direct links from email or chat pass through sign-in first and proceed immediately if you already have a valid session.

Both the public page and the control port serve the same admin routes under `/admin/`: `/admin/` (node page), `/admin/settings`, `/admin/discord/admin`, `/admin/account`, and `/admin/users`.

## The first admin

Sign-in requires an invite, and the first admin invite must be generated from the node's console rather than the web UI. On the node:

```bash
astar-server admin invite --role admin --name W1ABC
```

In a container:

```bash
podman exec iaxnode astar-server admin invite --role admin --name W1ABC
```

The command prints a single-use link valid for 1 hour:

```
https://n12345.example.org/admin/invite#Zq3…
```

Open the link on the device you will use to sign in, keep or edit the display name, and register a passkey or security key (admins cannot sign in with an authenticator app; see [Roles](#roles)). Once registration completes, you are signed in as an admin and the invite link is consumed.

If the node does not yet have a public page, the link uses `http://localhost:8730/admin/invite#…` and the command prints the `ssh -L` command needed to open it from your local machine.

On the control port (`http://127.0.0.1:8730/` via SSH tunnel), a node with no admins displays **No admin yet** with a **Create an admin invite** button that performs the same action.

`astar-server admin` locates `node.toml` at `/etc/iaxnode/node.toml` or `/etc/astar/node.toml` by default; pass `--config <path>` to specify another path. It works whether or not the node is running.

| Command | Description |
|---|---|
| `astar-server admin invite --role admin\|viewer [--name N] [--hours H]` | Create a new user invite. Defaults to 1 hour for admins and 24 hours for listeners; `--hours` accepts 5 minutes to 7 days. |
| `astar-server admin invite --user N [--hours H]` | Create a re-enroll link to add a sign-in method to existing user `N` (used for account recovery). |
| `astar-server admin users` | List users, roles, and sign-in method counts. |
| `astar-server admin revoke-sessions --user N` | Sign user `N` out of all sessions. |

## Ways to sign in

| Method | Description | Notes |
|---|---|---|
| **Passkey** | Face ID, Touch ID, Windows Hello, Android, or a password manager (iCloud Keychain, Google Password Manager, 1Password, Bitwarden). | Recommended. Bound to the origin that created it, making it phishing-resistant. Synced passkeys work across your devices. Use **Sign in with a passkey** or select it from the username autofill menu. |
| **Security key with a PIN** | YubiKey 5, SoloKey, Feitian, or similar FIDO2 key. | Select **Use a security key or code**, enter your name, and tap the key. |
| **Security key without a PIN** | Older U2F-only key. Check **My key has no PIN** when registering and signing in. | Provides possession-only verification, equivalent in assurance level to an authenticator app. |
| **Authenticator app** | Google Authenticator, Authy, 1Password, Aegis, or any TOTP app (6-digit codes). | **Listeners only for sign-in.** Admins may use TOTP only for step-up confirmation after signing in with a passkey or security key. Works across hostnames, making it useful for listeners during hostname changes. Because codes are phishable, 5 failed codes from one address lock out code attempts from that address for 15 minutes (doubling to 30 minutes, 1 hour, up to 24 hours); signing in from that address with another method clears the lockout. Failed codes from addresses you have never signed in from throttle only unknown addresses for at most 15 minutes, never previously used addresses, so external callers cannot lock you out. The next sign-in reports the failed attempt count. Passkeys and security keys are never locked out. |

Users can register multiple methods of each type and add, rename, or remove them on **Account** (`/admin/account`). Users cannot remove their last sign-in method, and admins cannot remove their last passkey or security key.

## Roles

| Role | Permissions |
|---|---|
| **Admin** | Full access: node page, keying, linking, Settings, Discord, users, and invites. |
| **Listener** (`viewer`) | Listen-only access when the public page is private (`anonymous_status = false`). |

The last remaining admin cannot be demoted to listener or deleted.

**Admins must sign in with a passkey or security key, never an authenticator-app code.** Rate limiting slows code guessing but does not eliminate it: distributed attempts across many addresses can test roughly 100 codes per day against a single account. While acceptable for read-only listeners, this risk is unacceptable for admin accounts that can key the transmitter and modify node configuration. Accordingly:

- Admin invites and admin re-enroll links offer only passkey or security key registration.
- **Make admin** requires the target user to already have a passkey or security key; send a re-enroll link first if needed.
- An admin's last passkey or security key cannot be removed.
- Entering a TOTP code for an admin at sign-in returns the same error as an invalid code, avoiding role disclosure. Once signed in, admins can still use TOTP for step-up confirmation.

An admin created before this policy who has only an authenticator app can continue signing in with it until they add a passkey or security key. The server logs a startup warning naming these accounts, and **Account** prompts them to add a passkey or security key; once added, codes are disabled for sign-in.

## Inviting people

From **Users & invites** (`/admin/users`, admins only), select **New invite**, choose the role (admin or listener), optionally set a name, and choose an expiration (1 hour, 24 hours, or 7 days). The link and QR code are displayed **once**. Each invite is single-use until expiration and can be canceled early with **Revoke**. Redeemed invites remain listed for 7 days, showing who used them and when.

Pending invites are tied to the admin who created them. Deleting that admin, demoting them to listener, or triggering **Sign out everywhere** (via the UI or `astar-server admin revoke-sessions`) revokes all pending invites they created. Listeners retain self-generated re-enroll links except when **Sign out everywhere** is triggered, which revokes those as well.

`/admin/users` lists all users with their sign-in methods and last sign-in timestamp, along with **Make admin/listener**, **Sign out everywhere**, **Re-enrol link**, individual method removal (never the last method), and **Delete**. **Activity** shows the last 500 events: sign-ins, failures, lockouts, invites, added/removed methods, role changes, and web key-ups with the acting username. Failed sign-ins are aggregated per kind, user, and address per hour with count (`×N`) and start time so brute-force floods cannot evict other events from the 500-entry log.

Sign-in rate limits group IPv6 clients by `/64` prefix rather than individual address so rotating interface identifiers does not bypass limits.

## Sessions and "Confirm it's you"

Sessions expire after 7 days of inactivity and 30 days maximum (`session_idle_days`, `session_max_days`). **Account** lists all active browser sessions with **Sign out** and **Sign out everywhere else**.

Open tabs do not outlive their sessions: the admin event stream (and, on private pages, the listener event and audio streams) checks session validity every 5 seconds and disconnects if the session is signed out, expired, the user is deleted, or (for the admin stream) the user is no longer an admin. Open streams do not count as activity and do not extend idle sessions.

Sensitive operations require a sign-in method verified within the last 10 minutes (`step_up_minutes`): setting secrets, saving settings, restarting or shutting down the node, and managing users, invites, or your own sign-in methods. If the last verification is older, a **Confirm it's you** prompt requests any registered method before proceeding. Keying and linking never require step-up verification; transmissions are bounded by the transmit timeout and logged in **Activity**.

## Losing a device

- **Another method is available:** Sign in with it and remove the lost method on **Account**. Removing a method signs out all other browsers authenticated with that method (excluding your current browser), terminating the lost device's session. The same applies when an admin removes a method. Sessions created before method tracking was introduced are signed out whenever any method is removed.
- **No methods left:** Have an admin send a **Re-enrol link** from **Users & invites**.
- **Only admin, no methods left:** Run `astar-server admin invite --user <your name>` on the node console.

Removing a passkey deletes only the node's record. Your browser or password manager may still retain its local entry; see **Account → Manage passkeys in your browser** for cleanup locations.

## Moving to your own domain

Passkeys and security keys are bound to the hostname (relying-party ID) where they were created. Authenticator apps work on any hostname.

1. Add the new hostname to `[web] public_hostnames` while keeping the old one. The node serves both hostnames and obtains a certificate for the new one.
2. While signed in on the old hostname, each user opens **Account → Set up another device or hostname** to generate a 15-minute link for their own account, opens it on the new hostname, and registers a passkey there. (Listeners may alternatively sign in on the new hostname with their authenticator app and add a passkey; admins must use the link.)
3. Once all users have migrated, remove the old hostname.

**Account** warns if none of your passkeys match the current hostname. Saving hostname changes on the Settings page lists affected users and prompts for confirmation; if the change would leave no admin able to sign in, the save is refused and the recovery CLI command is shown.

If you control a parent domain, `[web] rp_id` avoids hostname migrations: setting `rp_id = "example.org"` allows passkeys created on `node.example.org` to work on `n2.example.org`. `rp_id` must be a parent domain of every public hostname and must not be a shared suffix such as `sslip.io`. Changing `rp_id` requires the same migration process as changing hostnames.

## The EchoLink card

When `[echolink]` is configured, the node page (`/admin/`) displays an **EchoLink** card for manually dialing and disconnecting EchoLink stations. Without `[echolink]`, the card is hidden. For configuration details, see [EchoLink](echolink.md).

The card contains:

* **Login status:** Displays *Logged in as KX7ABC-L* once accepted by the directory. Prior to that, it displays *Logging in as KX7ABC-L…*, *Not logged in (KX7ABC-L)*, or *Login failed for KX7ABC-L*, along with any error reason (such as *no password: set the echolink:KX7ABC-L secret*).
* **Connected stations table:** One row per station showing callsign, node number, state (*connecting* or *connected*), a **talking** pill while receiving audio, a **stopped at 10 min** pill (with hover text) when continuous transmission was paused, uptime, and a **Disconnect** button for that station. When idle, the table displays *no stations*.
* **Dial input:** Enter a node number (`9999`) or callsign (`*ECHOTEST*`) and click **Dial**. The target must exist in the directory list. If rejected, the reason appears below the input (for example, *Not in the station list yet — refreshing…*).

Callsigns, descriptions, and error strings originating from remote stations or the EchoLink directory are rendered strictly as plain text. The card calls [`POST /echolink`](control-api.md#post-echolink), which is restricted to the console and signed-in admins.

## Settings

```toml
[control]
bind = "127.0.0.1:8730"
loopback_login = false   # true: loopback needs sign-in too (shared hosts)

[web]
anonymous_status = true  # false: the listener page and its streams need a session
admin_on_public = true   # serve sign-in and /admin on the public page
rp_id = ""               # "" = each hostname on its own; or a parent domain you own
session_idle_days = 7    # 1–30
session_max_days = 30    # session_idle_days–90
step_up_minutes = 10     # 2–60
```

| Key | Default | Description |
|---|---|---|
| `[control] loopback_login` | `false` | When `false`, loopback peers on the control port act as the console admin without sign-in. Requests with `Forwarded` or `X-Forwarded-For` headers are never granted loopback trust, preventing a local reverse proxy from exposing admin access. When `true`, all callers must sign in and recovery is available only via `astar-server admin`. |
| `[web] anonymous_status` | `true` | When `false`, the listener page, status feed, and audio/event streams require a signed-in listener or admin. On builds or listeners without sign-in, these routes are refused instead of served publicly. |
| `[web] admin_on_public` | `true` | Serve sign-in and `/admin/` routes on the public listener (requires `public_bind`). When `false`, the public page is read-only and its Admin link shows SSH tunnel instructions. |
| `[web] rp_id` | `""` | Relying-party ID for passkeys. See [Moving to your own domain](#moving-to-your-own-domain). |
| `[web] session_idle_days` | `7` | Idle session timeout in days (1–30). |
| `[web] session_max_days` | `30` | Maximum session lifetime in days (`session_idle_days`–90). |
| `[web] step_up_minutes` | `10` | Step-up verification window in minutes for "Confirm it's you" (2–60). |

All settings in this section take effect on the next restart.

## Where it is kept

Authentication state is stored in `auth.json` inside the state directory (`state/` alongside `node.toml`, or systemd's `StateDirectory`), with mode `0600` in a `0700` directory. It stores users, passkey public keys, TOTP secrets, hashed session cookies, hashed invite tokens, and the activity log. If `auth.json` is unreadable or readable by other users, the node continues running with sign-in disabled and displays the reason on the node page:

```bash
chmod 600 state/auth.json
```

Contents of `auth.json` are never written to logs, status feeds, or error messages.
