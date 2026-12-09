// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
use std::net::SocketAddr;
use std::time::Duration;

use astar_asl3::PortalCredentials;
use astar_console::OperatingMode;
use astar_iax::{CodecPolicy, IncomingCallPolicy, KnownNodes};

/// How the node answers inbound calls. Re-exported from `astar-console` so
/// the station, the console session, and the FFI all share one `AnswerPolicy`.
pub use astar_console::AnswerPolicy;

/// Outbound node-registration recipe. **Secret-free** — the registrar password
/// comes from a runtime resolver hook ([`crate::Station::set_secret_resolver`]),
/// never from config.
#[derive(Clone, Debug)]
pub struct RegisterConfig {
    /// The registrar to try first.
    pub peer: std::net::SocketAddr,
    /// Further registrars to try when `peer` stops answering, tried in order
    /// and then cyclically. Empty is the old behaviour: one address, forever.
    ///
    /// This exists because a registrar hostname is commonly several hosts
    /// that do **not** behave alike from a given source address.
    /// `register.allstarlink.org` resolves to three, and a node on one VPS
    /// measured, seven weeks apart:
    ///
    /// | | 2026-07-20 | 2026-08-30 |
    /// |---|---|---|
    /// | `52.21.169.197` | REGAUTH | silent |
    /// | `52.44.147.201` | REGAUTH | REGAUTH |
    /// | `52.20.63.146` | silent | REGAUTH |
    ///
    /// Pinning one address is therefore a bet that gets re-lost whenever the
    /// far end changes, and losing it is silent: REGREQs go out and nothing
    /// comes back. That node was unregistered for nine days. Rotating on
    /// failure turns a permanent outage into a delay of one retry.
    pub fallbacks: Vec<std::net::SocketAddr>,
    /// The username/node id to register AS (e.g. `"77777"`).
    pub username: String,
    /// Requested refresh interval.
    pub refresh: Duration,
}

impl RegisterConfig {
    /// Build from `host:port`, resolving a hostname to every address it has.
    ///
    /// A literal `IP:port` yields exactly one candidate and behaves as
    /// before. A hostname yields all of them, first as `peer` and the rest as
    /// [`Self::fallbacks`] — which is the point: one address is a single
    /// point of failure that fails silently.
    ///
    /// # Errors
    /// The `io::Error` from resolution, or `AddrNotAvailable` when the name
    /// resolves to nothing.
    pub fn resolve(
        host_port: &str,
        username: impl Into<String>,
        refresh: Duration,
    ) -> std::io::Result<RegisterConfig> {
        use std::net::ToSocketAddrs;
        let mut addrs = host_port.to_socket_addrs()?;
        let peer = addrs.next().ok_or_else(|| {
            std::io::Error::new(
                std::io::ErrorKind::AddrNotAvailable,
                format!("{host_port} resolved to no addresses"),
            )
        })?;
        Ok(RegisterConfig {
            peer,
            fallbacks: addrs.collect(),
            username: username.into(),
            refresh,
        })
    }

    /// Every candidate, `peer` first. Never empty.
    #[must_use]
    pub fn candidates(&self) -> Vec<std::net::SocketAddr> {
        let mut all = Vec::with_capacity(1 + self.fallbacks.len());
        all.push(self.peer);
        all.extend_from_slice(&self.fallbacks);
        all
    }
}

/// Node-mode configuration. **Secret-free** — inbound credentials (for
/// auth=Required) live in `policy.credentials`, and registration secrets
/// arrive via a runtime resolver hook ([`crate::Station::set_secret_resolver`]),
/// never here.
#[derive(Debug)]
pub struct NodeConfig {
    /// Listener bind address (default `0.0.0.0:4569`).
    pub bind: SocketAddr,
    /// Inbound-call policy (auth/calltoken/credentials). `decision` is forced
    /// to `AppDecide` internally so the engine gates every offer.
    pub policy: IncomingCallPolicy,
    /// Auto vs manual answer.
    pub answer: AnswerPolicy,
    /// Optional outbound registration: when `Some`, the node registers itself
    /// AS a node with an upstream registrar so callers can reach it by node
    /// number. Secret-free — the password is resolved at runtime. `None` = the
    /// node only listens, it does not register.
    pub register: Option<RegisterConfig>,
    /// Maximum simultaneous inbound calls (default `20`).
    pub max_calls: usize,
    /// Optional inbound node allowlist (iax-91c9). When `Some` and non-empty,
    /// callers whose node id is not on the list are rejected ("not authorized")
    /// at call-setup time. `None`/empty = admit all (backward compatible).
    pub allowlist: Option<KnownNodes>,
}

impl Default for NodeConfig {
    fn default() -> Self {
        Self {
            bind: "0.0.0.0:4569".parse().expect("valid default bind"),
            policy: IncomingCallPolicy::default(),
            answer: AnswerPolicy::default(),
            register: None,
            max_calls: 20,
            allowlist: None,
        }
    }
}

/// Station configuration. **Secret-free except `secret`**, which is a guest
/// secret (default `"allstar"`), never a portal password. No portal password
/// is stored in plain config — WT credentials live in [`PortalCredentials`],
/// which `astar-asl3` is responsible for zeroizing.
///
/// Deliberately **not** `#[derive(Debug)]`: it holds [`PortalCredentials`]
/// (which carries a portal password), and a derived `Debug` would risk leaking
/// it through logs. If a redacted view is ever needed, hand-write one.
pub struct StationConfig {
    /// Capture device substring; `None` = system default.
    pub input: Option<String>,
    /// Playback device substring; `None` = system default.
    pub output: Option<String>,
    /// Portal credentials for WT token minting; `None` = no WT path.
    pub portal: Option<PortalCredentials>,
    /// Guest secret (default `"allstar"`).
    pub secret: String,
    /// Operating mode applied at construction (default Wt). Flip live with [`crate::Station::set_mode`].
    pub mode: OperatingMode,
    /// Node-mode configuration (listener bind, inbound policy, answer mode).
    /// `None` = use [`NodeConfig::default`] when switching to Node mode.
    pub node: Option<NodeConfig>,
    /// Override for the portal base URL used by the WT token mint
    /// ([`crate::Station::connect_wt`] / [`crate::Station::test_mint_token`]).
    /// `None` = the live `AllStarLink` portal. Set only to point at a staging or
    /// stub portal (e.g. an offline test harness); not exposed across the C-ABI.
    pub portal_base: Option<String>,
    /// Override for the ASL002 `AppAuth` API origin, the second sign-in the mint
    /// pairs with the Web Transceiver mint. `None` = `portal_base` when that is
    /// set (so a station aimed at a stub portal never reaches the live API),
    /// else the live `https://api.allstarlink.org`. Tests only, like
    /// `portal_base`; not exposed across the C-ABI.
    pub appauth_base: Option<String>,
    /// The `AppAuth` `client-id`: a `UUIDv4` the embedder generates once per
    /// install and keeps (the macOS app in its preferences, `astar-server` in
    /// its state directory). Not a credential: `AllStarLink` uses it only for
    /// rate limiting. `None`, or anything not UUID-shaped, makes the station
    /// generate one of its own at construction — a fallback that lasts only as
    /// long as that station, so a long-lived embedder should persist its own.
    pub app_client_id: Option<String>,
    /// How the WT-shaped mint signs in: Web Transceiver then `AppAuth` (the
    /// default, and the macOS app's), `AppAuth` then Web Transceiver
    /// (`astar-server`'s default), or either one alone. A user setting: the C
    /// ABI carries it as `IaxConfig.portal_auth`.
    pub portal_auth: astar_asl3::PortalAuth,
    /// The station's codec negotiation policy (iax-31f7, iax-4348). Default
    /// `UlawOnly`. Three things at once, and they are deliberately one field:
    ///
    /// * **It pins the station's audio pipeline rate**, at construction,
    ///   before anything can build the engine — 16 kHz for a policy that can
    ///   offer slin16, else 8 kHz. The rate is fixed when the engine is built
    ///   and every dial's policy is capped to it, so a `prefer_slin16` station
    ///   only really offers slin16 if this is known first. It is what makes
    ///   the app and `astar-server` slin16 stations whichever network — IAX2,
    ///   M17, D-Star or System Fusion — happens to start first.
    /// * **It is the policy for OUTBOUND calls** (`connect`/`connect_wt`).
    /// * **It is the DEFAULT for inbound calls.** `enable_inbound` and
    ///   `set_mode(Node)` fill it into the inbound policy whenever the caller
    ///   left `node.policy.codec_policy` at its own `UlawOnly` default. Set
    ///   that field to anything else for an asymmetric inbound/outbound
    ///   policy; it is then honoured as given.
    pub codec_policy: CodecPolicy,
    /// The USB serial numbers of the AMBE vocoder sticks this station may
    /// open (vocoder trust, on-air safety). Default empty: no hardware
    /// vocoder is opened — D-Star, YSF, NXDN and DMR connects are refused
    /// with [`astar_codec::vocoder_trust::NO_TRUSTED_VOCODER`] — until the embedder
    /// supplies enrolled serials here or via
    /// [`crate::Station::set_vocoder_trust`]. Local machine data: never ship
    /// a default list.
    pub vocoder_trust: astar_codec::vocoder_trust::VocoderTrust,
}

impl Default for StationConfig {
    fn default() -> Self {
        Self {
            input: None,
            output: None,
            portal: None,
            secret: "allstar".to_string(),
            mode: OperatingMode::Wt,
            node: None,
            portal_base: None,
            appauth_base: None,
            app_client_id: None,
            portal_auth: astar_asl3::PortalAuth::WtFirst,
            codec_policy: CodecPolicy::default(),
            vocoder_trust: astar_codec::vocoder_trust::VocoderTrust::default(),
        }
    }
}

/// Inbound-listener configuration — the public surface for always-on node
/// mode (iax-a1fb P2). [`NodeConfig`] is kept for the internal shim; this
/// struct is what consumers construct.
///
/// Note: `Clone` is implemented manually because [`IncomingCallPolicy`] does
/// not implement `Clone` (it holds `Arc<Secret>`; see `clone_policy`).
#[derive(Debug)]
pub struct InboundConfig {
    /// Listener bind address (default `0.0.0.0:4569`).
    pub bind: SocketAddr,
    /// Inbound-call policy (auth/calltoken/credentials).
    pub policy: IncomingCallPolicy,
    /// Auto vs manual answer.
    pub answer: AnswerPolicy,
    /// Maximum simultaneous inbound calls (default `20`).
    pub max_calls: usize,
    /// Optional inbound node allowlist (iax-91c9). When `Some` and non-empty,
    /// callers whose node id is not on the list are rejected ("not authorized")
    /// at call-setup time, BEFORE answer/adopt. `None`/empty = admit all
    /// (backward compatible). Orthogonal to `policy.auth`.
    pub allowlist: Option<KnownNodes>,
}

impl Clone for InboundConfig {
    fn clone(&self) -> Self {
        Self {
            bind: self.bind,
            policy: clone_policy(&self.policy),
            answer: self.answer,
            max_calls: self.max_calls,
            allowlist: self.allowlist.clone(),
        }
    }
}

impl Default for InboundConfig {
    fn default() -> Self {
        Self {
            bind: "0.0.0.0:4569".parse().expect("valid default bind"),
            policy: IncomingCallPolicy::default(),
            answer: AnswerPolicy::Auto,
            max_calls: 20,
            allowlist: None,
        }
    }
}

/// Clone an [`IncomingCallPolicy`] field-by-field (it is not `Clone`; the
/// per-username credential map holds `Arc<Secret>`, so cloning it shares the
/// zeroizing secret rather than copying plaintext — iax-f755 L5).
pub(crate) fn clone_policy(p: &IncomingCallPolicy) -> IncomingCallPolicy {
    IncomingCallPolicy {
        calltoken: p.calltoken,
        auth: p.auth,
        decision: p.decision,
        auto_answer: p.auto_answer,
        accept_decision_timeout: p.accept_decision_timeout,
        allow_plaintext: p.allow_plaintext,
        credentials: p.credentials.clone(),
        // `Arc` clone — shares the resolver, copies no plaintext (iax-99cd).
        credential_resolver: p.credential_resolver.clone(),
        codec_policy: p.codec_policy,
        packet_slot: p.packet_slot.clone(),
        sstv_packet_slot: p.sstv_packet_slot.clone(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inbound_config_defaults() {
        let c = InboundConfig::default();
        assert_eq!(c.bind, "0.0.0.0:4569".parse().unwrap());
        assert_eq!(c.max_calls, 20);
        assert_eq!(c.answer, AnswerPolicy::Auto);
    }
}
