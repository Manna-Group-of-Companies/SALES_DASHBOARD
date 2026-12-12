/**
 * Firebase Cloud Messaging, for the relay at /push/send (push/send.js).
 *
 * Why a relay at all: ERPNext's Server Scripts decide WHO to ring when a rep
 * raises an order (app/server/push_new_order.py), but FCM's HTTP v1 API wants
 * an OAuth token signed with the Firebase service account's RSA key, and
 * safe_exec has nothing that can sign. Google shut the old server-key API in
 * 2024. So the Server Script posts the tokens and the words here, with a
 * shared secret, and this signs and sends.
 *
 * The service account is the Firebase project the CMMS app already uses
 * (cmms-f172a); the field-sales app is a second Android app in it.
 *
 * No `onRequest` export: this file is a library, not a route.
 */

const SCOPE = 'https://www.googleapis.com/auth/firebase.messaging';
const TOKEN_URL = 'https://oauth2.googleapis.com/token';

/** The most tokens one call may carry; a team manager plus the GM is a handful. */
export const MAX_TOKENS = 100;

/**
 * The service account from the PUSH secret: the JSON itself, or that JSON
 * base64-encoded (dashboards mangle multi-line values). Null when unset.
 */
export function parseServiceAccount(raw) {
  const text = (raw || '').trim();
  if (!text) return null;
  const json = text.startsWith('{') ? text : atob(text);
  const account = JSON.parse(json);
  if (!account.project_id || !account.private_key || !account.client_email) {
    throw new Error('The Firebase service account is missing project_id, private_key or client_email');
  }
  return account;
}

/** Same answer in the same time whatever matches, and no secret shorter than 32. */
export function secretMatches(given, expected) {
  if (typeof given !== 'string' || typeof expected !== 'string') return false;
  if (expected.length < 32 || given.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i += 1) diff |= given.charCodeAt(i) ^ expected.charCodeAt(i);
  return diff === 0;
}

/**
 * What the Server Script sent, checked and trimmed, or a string saying what
 * is wrong. FCM data values must all be strings.
 */
export function readInput(body) {
  if (!body || typeof body !== 'object') return 'Send a JSON object.';
  const tokens = Array.isArray(body.tokens)
    ? [...new Set(body.tokens.filter((t) => typeof t === 'string' && t.length >= 20 && t.length <= 512))]
    : [];
  if (!tokens.length) return 'No tokens.';
  if (tokens.length > MAX_TOKENS) return `At most ${MAX_TOKENS} tokens.`;
  const title = typeof body.title === 'string' ? body.title.trim().slice(0, 200) : '';
  if (!title) return 'No title.';
  const text = typeof body.body === 'string' ? body.body.trim().slice(0, 1000) : '';
  const data = {};
  if (body.data && typeof body.data === 'object') {
    for (const [k, v] of Object.entries(body.data)) {
      if (v != null) data[String(k).slice(0, 60)] = String(v).slice(0, 500);
    }
  }
  const tag = typeof body.tag === 'string' ? body.tag.slice(0, 100) : '';
  // The Android channel the phone draws it on; anything else is a new order.
  const channel = CHANNELS.includes(body.channel) ? body.channel : 'new_orders';
  // Where a tap opens the dashboard, for a browser: a path on this site only,
  // never another site's address.
  const link = typeof body.link === 'string' && /^\/(?!\/)[\w\-/?=&.%]*$/.test(body.link) ? body.link.slice(0, 200) : '';
  return { tokens, title, body: text, data, tag, channel, link };
}

/** The channels the phone creates (app/lib/services/push_service.dart). */
export const CHANNELS = ['new_orders', 'item_requests'];

/**
 * One FCM v1 message. A notification AND data: Android draws the
 * notification itself when the app is closed or in the background (on the
 * `new_orders` channel the app creates, which rings and pops up), and the
 * data says which order to open on a tap. High priority so Doze does not
 * hold it; an hour to live, since an order announced tomorrow is not news.
 */
export function buildMessage(token, input) {
  const android = {
    priority: 'HIGH',
    ttl: '3600s',
    notification: { channel_id: input.channel || 'new_orders', sound: 'default' },
  };
  if (input.tag) android.notification.tag = input.tag;
  const message = {
    token,
    notification: { title: input.title, body: input.body },
    data: input.data,
    android,
  };
  // A browser (the accounts staff on the dashboard, 12 Dec 2026): the
  // dashboard's service worker (public/push-sw.js) draws it and opens the
  // link on a tap. Ignored by a phone.
  if (input.link) {
    message.data = { ...input.data, link: input.link };
    message.webpush = {
      headers: { Urgency: 'high', TTL: '86400' },
      fcm_options: { link: input.link },
    };
  }
  return { message };
}

/** Firebase's ways of saying "that phone is gone": the row should be dropped. */
export function isDeadToken(status, errorBody) {
  const err = (errorBody && errorBody.error) || {};
  const codes = (err.details || []).map((d) => d && d.errorCode).filter(Boolean);
  if (status === 404 || codes.includes('UNREGISTERED')) return true;
  if (status === 400 && /registration token/i.test(err.message || '')) return true;
  return false;
}

function base64url(bytes) {
  let s = '';
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  for (let i = 0; i < arr.length; i += 1) s += String.fromCharCode(arr[i]);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function pemToDer(pem) {
  const b64 = pem.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i += 1) out[i] = bin.charCodeAt(i);
  return out.buffer;
}

/** The signed JWT Google trades for an access token (RS256, one hour). */
export async function signJwt(account, nowSeconds) {
  const enc = new TextEncoder();
  const header = base64url(enc.encode(JSON.stringify({ alg: 'RS256', typ: 'JWT' })));
  const claims = base64url(
    enc.encode(
      JSON.stringify({
        iss: account.client_email,
        scope: SCOPE,
        aud: TOKEN_URL,
        iat: nowSeconds,
        exp: nowSeconds + 3600,
      }),
    ),
  );
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(account.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, enc.encode(`${header}.${claims}`));
  return `${header}.${claims}.${base64url(sig)}`;
}

// Kept for the life of the isolate; Google's token lasts an hour.
let cached = { email: '', token: '', until: 0 };

export async function accessToken(account, fetchImpl = fetch) {
  const now = Math.floor(Date.now() / 1000);
  if (cached.email === account.client_email && cached.until - 120 > now) return cached.token;
  const jwt = await signJwt(account, now);
  const res = await fetchImpl(TOKEN_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: `grant_type=${encodeURIComponent('urn:ietf:params:oauth:grant-type:jwt-bearer')}&assertion=${jwt}`,
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok || !json.access_token) {
    throw new Error(`Google refused the service account: ${res.status} ${json.error_description || json.error || ''}`.trim());
  }
  cached = { email: account.client_email, token: json.access_token, until: now + (json.expires_in || 3600) };
  return cached.token;
}

/**
 * Sends [input] to every token, all at once. Returns how many went, which
 * tokens are gone for good, and how many failed for any other reason.
 */
export async function sendAll(account, input, fetchImpl = fetch) {
  const bearer = await accessToken(account, fetchImpl);
  const url = `https://fcm.googleapis.com/v1/projects/${account.project_id}/messages:send`;
  const results = await Promise.all(
    input.tokens.map(async (token) => {
      try {
        const res = await fetchImpl(url, {
          method: 'POST',
          headers: { Authorization: `Bearer ${bearer}`, 'Content-Type': 'application/json' },
          body: JSON.stringify(buildMessage(token, input)),
        });
        if (res.ok) return { token, ok: true };
        const body = await res.json().catch(() => ({}));
        return { token, ok: false, dead: isDeadToken(res.status, body), error: `${res.status} ${body?.error?.message || ''}`.trim() };
      } catch (e) {
        return { token, ok: false, dead: false, error: String(e && e.message ? e.message : e) };
      }
    }),
  );
  const dead = results.filter((r) => r.dead).map((r) => r.token);
  const failed = results.filter((r) => !r.ok && !r.dead);
  return {
    sent: results.filter((r) => r.ok).length,
    dead,
    failed: failed.length,
    errors: failed.slice(0, 5).map((r) => r.error),
  };
}
