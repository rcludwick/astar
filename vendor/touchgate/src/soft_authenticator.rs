// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! A synchronous software authenticator for tests: a browser and an
//! authenticator in one, with no hardware, no network and no async runtime.
//!
//! It takes the options a `begin` route answers with (`{"publicKey": ...}`)
//! and returns the credential JSON a `finish` route accepts, the same shape
//! `passkey.js` posts. It speaks ES256 only, attests with `"none"`, keeps its
//! credentials in memory by relying-party ID, and counts signatures per
//! credential: 1 at registration, then one more on every sign-in.
//!
//! Two kinds:
//!
//! * [`SoftAuthenticator::new`] — a passkey: discoverable credentials (a
//!   sign-in with an empty allow list finds one, and returns its user
//!   handle) and user verification.
//! * [`SoftAuthenticator::security_key`] — a key without a PIN: credentials
//!   are found only through the allow list, and it never verifies the user.
//!
//! It does not check the origin against the relying-party ID, as a real
//! browser would: a test hands it a wrong origin to see the server refuse.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use ciborium::value::{Integer, Value as Cbor};
use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

const FLAG_UP: u8 = 0x01;
const FLAG_UV: u8 = 0x04;
const FLAG_AT: u8 = 0x40;
/// COSE algorithm ES256.
const ES256: i64 = -7;

/// Why the authenticator declined.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SoftError {
    /// The options are not WebAuthn options it understands: the field named.
    BadOptions(&'static str),
    /// The relying party offered no ES256.
    NoAlgorithm,
    /// The relying party asked for user verification this key cannot do.
    UserVerification,
    /// It already holds a credential the exclude list names.
    Excluded,
    /// It holds no credential the request can use.
    NoCredential,
}

impl std::fmt::Display for SoftError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::BadOptions(field) => write!(f, "the options have no usable {field}"),
            Self::NoAlgorithm => f.write_str("the relying party offered no ES256"),
            Self::UserVerification => f.write_str("this authenticator cannot verify the user"),
            Self::Excluded => {
                f.write_str("this authenticator already holds an excluded credential")
            }
            Self::NoCredential => f.write_str("this authenticator holds no usable credential"),
        }
    }
}

impl std::error::Error for SoftError {}

/// One credential. The private key zeroizes itself on drop
/// (`p256::ecdsa::SigningKey` is `ZeroizeOnDrop`); no `Debug`.
#[derive(Clone)]
struct Credential {
    id: Vec<u8>,
    rp_id: String,
    user_handle: Vec<u8>,
    key: SigningKey,
    counter: u32,
}

// The private key wipes itself when a credential is dropped.
const _: fn() = || {
    fn zeroizes_on_drop<T: zeroize::ZeroizeOnDrop>() {}
    zeroizes_on_drop::<SigningKey>();
};

/// A software authenticator. `Clone` copies its keys and counters, which is
/// how a test makes a cloned key. No `Debug`: it holds private keys.
#[derive(Clone)]
pub struct SoftAuthenticator {
    discoverable: bool,
    verifies_user: bool,
    credentials: Vec<Credential>,
}

impl Default for SoftAuthenticator {
    fn default() -> Self {
        Self::new()
    }
}

impl SoftAuthenticator {
    /// A passkey: discoverable credentials and user verification.
    #[must_use]
    pub fn new() -> Self {
        Self {
            discoverable: true,
            verifies_user: true,
            credentials: Vec::new(),
        }
    }

    /// A security key without a PIN: non-discoverable credentials, no user
    /// verification.
    #[must_use]
    pub fn security_key() -> Self {
        Self {
            discoverable: false,
            verifies_user: false,
            credentials: Vec::new(),
        }
    }

    /// Answer a registration: `options` is the creation options as a
    /// `begin` route sends them; the result is the credential JSON for the
    /// `finish` route.
    ///
    /// # Errors
    /// Options it cannot read, no ES256 offered, user verification required
    /// of a key without it, or an excluded credential it already holds.
    pub fn register(&mut self, origin: &str, options: &Value) -> Result<Value, SoftError> {
        let pk = public_key(options);
        let rp_id = str_at(pk, &["rp", "id"], "rp.id")?.to_string();
        let challenge = str_at(pk, &["challenge"], "challenge")?;
        let user_handle = b64u_decode(str_at(pk, &["user", "id"], "user.id")?)
            .ok_or(SoftError::BadOptions("user.id"))?;
        let es256 = pk
            .get("pubKeyCredParams")
            .and_then(Value::as_array)
            .is_some_and(|ps| {
                ps.iter()
                    .any(|p| p["type"] == "public-key" && p["alg"].as_i64() == Some(ES256))
            });
        if !es256 {
            return Err(SoftError::NoAlgorithm);
        }
        self.check_uv(&pk["authenticatorSelection"]["userVerification"])?;
        let excluded = ids_in(pk.get("excludeCredentials"));
        if self
            .credentials
            .iter()
            .any(|c| c.rp_id == rp_id && excluded.contains(&c.id))
        {
            return Err(SoftError::Excluded);
        }

        let mut id = vec![0u8; 32];
        random(&mut id);
        let cred = Credential {
            id,
            rp_id,
            user_handle,
            key: new_key(),
            counter: 1,
        };
        let client_data = client_data("webauthn.create", challenge, origin);
        let mut auth_data = self.auth_data_head(&cred.rp_id, FLAG_AT, cred.counter);
        auth_data.extend_from_slice(&[0u8; 16]); // AAGUID: none
        let id_len = u16::try_from(cred.id.len()).expect("a 32-byte id");
        auth_data.extend_from_slice(&id_len.to_be_bytes());
        auth_data.extend_from_slice(&cred.id);
        auth_data.extend_from_slice(&cose_key(&cred.key));
        let attestation = cbor(&Cbor::Map(vec![
            (Cbor::Text("fmt".into()), Cbor::Text("none".into())),
            (Cbor::Text("attStmt".into()), Cbor::Map(Vec::new())),
            (Cbor::Text("authData".into()), Cbor::Bytes(auth_data)),
        ]));
        let transports = if self.discoverable {
            json!(["internal", "hybrid"])
        } else {
            json!(["usb"])
        };
        let id = b64u(&cred.id);
        self.credentials.push(cred);
        Ok(json!({
            "id": id,
            "rawId": id,
            "type": "public-key",
            "response": {
                "attestationObject": b64u(&attestation),
                "clientDataJSON": b64u(&client_data),
                "transports": transports,
            },
            "extensions": {},
        }))
    }

    /// Answer a sign-in: `options` is the request options as a `begin`
    /// route sends them; the result is the credential JSON for the `finish`
    /// route.
    ///
    /// # Errors
    /// Options it cannot read, user verification required of a key without
    /// it, or no credential for the relying party (and allow list, if any).
    pub fn sign_in(&mut self, origin: &str, options: &Value) -> Result<Value, SoftError> {
        let pk = public_key(options);
        let rp_id = str_at(pk, &["rpId"], "rpId")?.to_string();
        let challenge = str_at(pk, &["challenge"], "challenge")?;
        let allowed = ids_in(pk.get("allowCredentials"));
        // A resident credential is found by relying party alone; any other
        // only when the allow list names it. The newest one wins, as a user
        // picking the account they just made.
        let discoverable = self.discoverable;
        let flags = self.uv_flag();
        let cred = self
            .credentials
            .iter_mut()
            .rev()
            .filter(|c| c.rp_id == rp_id)
            .find(|c| {
                if allowed.is_empty() {
                    discoverable
                } else {
                    allowed.contains(&c.id)
                }
            })
            .ok_or(SoftError::NoCredential)?;
        if pk["userVerification"] == "required" && flags == 0 {
            return Err(SoftError::UserVerification);
        }
        cred.counter += 1;

        let client_data = client_data("webauthn.get", challenge, origin);
        let mut auth_data = Sha256::digest(rp_id.as_bytes()).to_vec();
        auth_data.push(FLAG_UP | flags);
        auth_data.extend_from_slice(&cred.counter.to_be_bytes());
        let mut signed = auth_data.clone();
        signed.extend_from_slice(&Sha256::digest(&client_data));
        let sig: Signature = cred.key.sign(&signed);
        let user_handle = discoverable.then(|| b64u(&cred.user_handle));
        let id = b64u(&cred.id);
        Ok(json!({
            "id": id,
            "rawId": id,
            "type": "public-key",
            "response": {
                "authenticatorData": b64u(&auth_data),
                "clientDataJSON": b64u(&client_data),
                "signature": b64u(sig.to_der().as_bytes()),
                "userHandle": user_handle,
            },
            "extensions": {},
        }))
    }

    fn uv_flag(&self) -> u8 {
        if self.verifies_user { FLAG_UV } else { 0 }
    }

    /// Refuse a "required" this key cannot meet.
    fn check_uv(&self, policy: &Value) -> Result<(), SoftError> {
        if policy == "required" && !self.verifies_user {
            return Err(SoftError::UserVerification);
        }
        Ok(())
    }

    /// RP ID hash, flags (UP, UV if it verifies, and `extra`), counter.
    fn auth_data_head(&self, rp_id: &str, extra: u8, counter: u32) -> Vec<u8> {
        let mut d = Sha256::digest(rp_id.as_bytes()).to_vec();
        d.push(FLAG_UP | self.uv_flag() | extra);
        d.extend_from_slice(&counter.to_be_bytes());
        d
    }
}

/// The `publicKey` member, or the options themselves when they are already it.
fn public_key(options: &Value) -> &Value {
    options.get("publicKey").unwrap_or(options)
}

fn str_at<'a>(v: &'a Value, path: &[&str], name: &'static str) -> Result<&'a str, SoftError> {
    path.iter()
        .try_fold(v, |v, k| v.get(*k))
        .and_then(Value::as_str)
        .ok_or(SoftError::BadOptions(name))
}

/// The credential ids in an allow or exclude list.
fn ids_in(list: Option<&Value>) -> Vec<Vec<u8>> {
    list.and_then(Value::as_array)
        .map(|l| {
            l.iter()
                .filter_map(|c| c["id"].as_str().and_then(b64u_decode))
                .collect()
        })
        .unwrap_or_default()
}

fn client_data(kind: &str, challenge: &str, origin: &str) -> Vec<u8> {
    serde_json::to_vec(&json!({
        "type": kind,
        "challenge": challenge,
        "origin": origin,
        "crossOrigin": false,
    }))
    .expect("JSON of strings")
}

fn b64u(b: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(b)
}

/// Base64url, with or without padding.
fn b64u_decode(s: &str) -> Option<Vec<u8>> {
    URL_SAFE_NO_PAD.decode(s.trim_end_matches('=')).ok()
}

fn random(buf: &mut [u8]) {
    getrandom::fill(buf).expect("the OS random number generator failed");
}

/// A fresh P-256 key from the OS generator.
fn new_key() -> SigningKey {
    loop {
        let mut bytes = [0u8; 32];
        random(&mut bytes);
        let key = SigningKey::from_slice(&bytes);
        zeroize::Zeroize::zeroize(&mut bytes);
        // Out of range (zero, or at least the group order) is vanishingly
        // rare; draw again.
        if let Ok(key) = key {
            return key;
        }
    }
}

/// The public key as a COSE key: EC2, ES256, P-256, x and y.
fn cose_key(key: &SigningKey) -> Vec<u8> {
    let point = key.verifying_key().to_sec1_point(false);
    let coord = |c: Option<&p256::FieldBytes>| Cbor::Bytes(c.expect("uncompressed").to_vec());
    let int = |i: i64| Cbor::Integer(Integer::from(i));
    cbor(&Cbor::Map(vec![
        (int(1), int(2)),
        (int(3), int(ES256)),
        (int(-1), int(1)),
        (int(-2), coord(point.x())),
        (int(-3), coord(point.y())),
    ]))
}

fn cbor(v: &Cbor) -> Vec<u8> {
    let mut out = Vec::new();
    ciborium::into_writer(v, &mut out).expect("CBOR into a Vec");
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;
    use webauthn_rs::prelude::{
        DiscoverableKey, PublicKeyCredential, RegisterPublicKeyCredential, Url, Webauthn,
        WebauthnBuilder,
    };

    const RP: &str = "node.example.test";
    const ORIGIN: &str = "https://node.example.test";

    fn webauthn() -> Webauthn {
        WebauthnBuilder::new(RP, &Url::parse(ORIGIN).unwrap())
            .unwrap()
            .rp_name("touchgate")
            .build()
            .unwrap()
    }

    fn reg_cred(v: Value) -> RegisterPublicKeyCredential {
        serde_json::from_value(v).unwrap()
    }

    fn auth_cred(v: Value) -> PublicKeyCredential {
        serde_json::from_value(v).unwrap()
    }

    /// A passkey registered for a fresh user: the user and the server's record.
    fn registered(
        w: &Webauthn,
        a: &mut SoftAuthenticator,
    ) -> (Uuid, webauthn_rs::prelude::Passkey) {
        let user = Uuid::new_v4();
        let (ccr, st) = w
            .start_passkey_registration(user, "alice", "Alice", None)
            .unwrap();
        let cred = a
            .register(ORIGIN, &serde_json::to_value(&ccr).unwrap())
            .unwrap();
        let pk = w.finish_passkey_registration(&reg_cred(cred), &st).unwrap();
        (user, pk)
    }

    #[test]
    fn registers_and_signs_in_against_webauthn_rs() {
        let w = webauthn();
        let mut a = SoftAuthenticator::new();
        let (_, pk) = registered(&w, &mut a);
        let (rcr, st) = w
            .start_passkey_authentication(std::slice::from_ref(&pk))
            .unwrap();
        let cred = a
            .sign_in(ORIGIN, &serde_json::to_value(&rcr).unwrap())
            .unwrap();
        let result = w
            .finish_passkey_authentication(&auth_cred(cred), &st)
            .unwrap();
        assert!(result.user_verified());
        assert_eq!(result.counter(), 2);
        assert_eq!(result.cred_id(), pk.cred_id());
    }

    #[test]
    fn discoverable_sign_in_returns_user_handle() {
        let w = webauthn();
        let mut a = SoftAuthenticator::new();
        let (user, pk) = registered(&w, &mut a);
        let (rcr, st) = w.start_discoverable_authentication().unwrap();
        let v = serde_json::to_value(&rcr).unwrap();
        assert_eq!(
            v["publicKey"]
                .get("allowCredentials")
                .and_then(Value::as_array)
                .map_or(0, Vec::len),
            0,
            "a discoverable request names no credential"
        );
        let cred = auth_cred(a.sign_in(ORIGIN, &v).unwrap());
        let (found, cred_id) = w.identify_discoverable_authentication(&cred).unwrap();
        assert_eq!(found, user);
        assert_eq!(cred_id, pk.cred_id().as_slice());
        let result = w
            .finish_discoverable_authentication(&cred, st, &[DiscoverableKey::from(&pk)])
            .unwrap();
        assert_eq!(result.counter(), 2);
    }

    #[test]
    fn security_key_variant_is_not_discoverable() {
        let w = webauthn();
        let mut a = SoftAuthenticator::security_key();
        let (ccr, st) = w
            .start_securitykey_registration(Uuid::new_v4(), "bob", "Bob", None, None, None)
            .unwrap();
        let cred = a
            .register(ORIGIN, &serde_json::to_value(&ccr).unwrap())
            .unwrap();
        let key = w
            .finish_securitykey_registration(&reg_cred(cred), &st)
            .unwrap();

        let (rcr, _) = w.start_discoverable_authentication().unwrap();
        assert_eq!(
            a.sign_in(ORIGIN, &serde_json::to_value(&rcr).unwrap())
                .err(),
            Some(SoftError::NoCredential)
        );

        let (rcr, st) = w
            .start_securitykey_authentication(std::slice::from_ref(&key))
            .unwrap();
        let cred = auth_cred(
            a.sign_in(ORIGIN, &serde_json::to_value(&rcr).unwrap())
                .unwrap(),
        );
        assert!(cred.response.user_handle.is_none());
        let result = w.finish_securitykey_authentication(&cred, &st).unwrap();
        assert!(!result.user_verified());
        assert_eq!(result.counter(), 2);

        // And it cannot make a passkey, which needs user verification.
        let (ccr, _) = w
            .start_passkey_registration(Uuid::new_v4(), "carol", "Carol", None)
            .unwrap();
        assert_eq!(
            a.register(ORIGIN, &serde_json::to_value(&ccr).unwrap())
                .err(),
            Some(SoftError::UserVerification)
        );
    }

    #[test]
    fn wrong_origin_is_refused_by_server() {
        let w = webauthn();
        let mut a = SoftAuthenticator::new();
        let (ccr, st) = w
            .start_passkey_registration(Uuid::new_v4(), "eve", "Eve", None)
            .unwrap();
        let cred = a
            .register(
                "https://elsewhere.example.test",
                &serde_json::to_value(&ccr).unwrap(),
            )
            .unwrap();
        assert!(w.finish_passkey_registration(&reg_cred(cred), &st).is_err());

        let (_, pk) = registered(&w, &mut a);
        let (rcr, st) = w
            .start_passkey_authentication(std::slice::from_ref(&pk))
            .unwrap();
        let cred = a
            .sign_in(
                "https://elsewhere.example.test",
                &serde_json::to_value(&rcr).unwrap(),
            )
            .unwrap();
        assert!(
            w.finish_passkey_authentication(&auth_cred(cred), &st)
                .is_err()
        );
    }

    #[test]
    fn an_excluded_credential_is_not_made_twice() {
        let w = webauthn();
        let mut a = SoftAuthenticator::new();
        let (user, pk) = registered(&w, &mut a);
        let (ccr, _) = w
            .start_passkey_registration(user, "alice", "Alice", Some(vec![pk.cred_id().clone()]))
            .unwrap();
        assert_eq!(
            a.register(ORIGIN, &serde_json::to_value(&ccr).unwrap())
                .err(),
            Some(SoftError::Excluded)
        );
    }

    #[test]
    fn a_clone_shares_the_key_but_not_the_counter() {
        let w = webauthn();
        let mut a = SoftAuthenticator::new();
        let (_, pk) = registered(&w, &mut a);
        let mut copy = a.clone();
        for want in [2, 3] {
            let (rcr, st) = w
                .start_passkey_authentication(std::slice::from_ref(&pk))
                .unwrap();
            let cred = a
                .sign_in(ORIGIN, &serde_json::to_value(&rcr).unwrap())
                .unwrap();
            let r = w
                .finish_passkey_authentication(&auth_cred(cred), &st)
                .unwrap();
            assert_eq!(r.counter(), want);
        }
        let (rcr, st) = w
            .start_passkey_authentication(std::slice::from_ref(&pk))
            .unwrap();
        let cred = copy
            .sign_in(ORIGIN, &serde_json::to_value(&rcr).unwrap())
            .unwrap();
        let r = w
            .finish_passkey_authentication(&auth_cred(cred), &st)
            .unwrap();
        assert_eq!(r.counter(), 2, "the copy's counter did not move");
    }
}
