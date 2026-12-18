// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later
// Built from web/passkey.ts by web/build.sh; do not edit.
(() => {
  // passkey.ts
  function b64uToBuf(s) {
    const b64 = String(s).replace(/-/g, "+").replace(/_/g, "/");
    const padded = b64 + "===".slice((b64.length + 3) % 4);
    const bin = atob(padded);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out.buffer;
  }
  function bufToB64u(buf) {
    const bytes = new Uint8Array(buf);
    let bin = "";
    for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
    return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  }
  function descriptors(list) {
    return Array.isArray(list) ? list.map((c) => Object.assign({}, c, { id: b64uToBuf(c.id) })) : list;
  }
  function creationOptions(json) {
    const pk = Object.assign({}, json.publicKey);
    pk.challenge = b64uToBuf(pk.challenge);
    pk.user = Object.assign({}, pk.user, { id: b64uToBuf(pk.user.id) });
    pk.excludeCredentials = descriptors(pk.excludeCredentials);
    return { publicKey: pk };
  }
  function requestOptions(json, mediation, signal) {
    const pk = Object.assign({}, json.publicKey);
    pk.challenge = b64uToBuf(pk.challenge);
    pk.allowCredentials = descriptors(pk.allowCredentials);
    const opts = { publicKey: pk };
    if (mediation) opts.mediation = mediation;
    if (signal) opts.signal = signal;
    return opts;
  }
  function credentialJSON(cred) {
    const r = cred.response;
    const out = {
      id: cred.id,
      rawId: bufToB64u(cred.rawId),
      type: cred.type,
      extensions: typeof cred.getClientExtensionResults === "function" ? cred.getClientExtensionResults() : {},
      response: { clientDataJSON: bufToB64u(r.clientDataJSON) }
    };
    if (r.attestationObject) {
      out.response.attestationObject = bufToB64u(r.attestationObject);
      if (typeof r.getTransports === "function") out.response.transports = r.getTransports();
    } else {
      out.response.authenticatorData = bufToB64u(r.authenticatorData);
      out.response.signature = bufToB64u(r.signature);
      out.response.userHandle = r.userHandle ? bufToB64u(r.userHandle) : null;
    }
    return out;
  }
  function ceremonyError(e) {
    const name = e && e.name;
    if (name === "NotAllowedError") return "Cancelled, or the authenticator didn't answer in time.";
    if (name === "InvalidStateError") return "That authenticator is already registered here.";
    if (name === "SecurityError") return "This page's address can't use passkeys; open it by name over HTTPS, or localhost.";
    if (name === "AbortError") return "";
    return "The browser couldn't finish that.";
  }
  async function post(path, body) {
    const tg = window.touchgate;
    if (tg && typeof tg.api === "function") return tg.api("POST", path, body);
    const meta = document.querySelector('meta[name="tg-api"]');
    const given = meta ? meta.content : "";
    const base = given.startsWith("/") && !given.startsWith("//") ? given : "";
    try {
      const res = await fetch(base + "/" + path, {
        method: "POST",
        headers: { Accept: "application/json", "Content-Type": "application/json" },
        credentials: "same-origin",
        cache: "no-store",
        body: JSON.stringify(body)
      });
      let data = {};
      try {
        data = await res.json();
      } catch (_e) {
        data = {};
      }
      return { status: res.status, data: data && typeof data === "object" ? data : {} };
    } catch (_e) {
      return { status: 0, data: { message: "Can't reach the server." } };
    }
  }
  function supported() {
    return !!(window.PublicKeyCredential && navigator.credentials);
  }
  async function register(begin, finish, body) {
    const b = await post(begin, body || {});
    if (b.status !== 200) return b;
    let cred;
    try {
      cred = await navigator.credentials.create(creationOptions(b.data.options));
    } catch (e) {
      return { status: -1, data: { message: ceremonyError(e) } };
    }
    return post(finish, { credential: credentialJSON(cred) });
  }
  async function ceremony(begin, finish, body, mediation, signal) {
    const b = await post(begin, body || {});
    if (b.status !== 200) return b;
    let cred;
    try {
      cred = await navigator.credentials.get(requestOptions(b.data.options, mediation, signal));
    } catch (e) {
      return { status: -1, data: { message: ceremonyError(e) }, begin: b.data };
    }
    const f = await post(finish, { credential: credentialJSON(cred) });
    f.begin = b.data;
    return f;
  }
  function signIn(begin, finish, body) {
    return ceremony(begin, finish, body);
  }
  function conditional(begin, finish, signal) {
    return ceremony(begin, finish, {}, "conditional", signal);
  }
  window.touchgate = Object.assign(window.touchgate || {}, {
    register,
    signIn,
    conditional,
    supported
  });
})();
