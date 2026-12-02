/**
 * POST /push/send — the relay ERPNext calls to ring phones through Firebase.
 * See ../_push.js for why it exists.
 *
 * Cloudflare Pages environment (Settings > Variables and Secrets, as secrets):
 *   FIREBASE_SERVICE_ACCOUNT  the service-account JSON (or it base64-encoded)
 *   PUSH_RELAY_SECRET         32+ characters; the same value goes into
 *                             ERPNext's Manna Push Settings.relay_secret
 *
 * Without either, it answers 503 and sends nothing.
 */
import { parseServiceAccount, readInput, secretMatches, sendAll } from '../_push.js';

const json = (status, body) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
  });

export async function onRequestPost({ request, env }) {
  const expected = (env && env.PUSH_RELAY_SECRET) || '';
  // Names only, never values: says which setting this deployment lacks.
  const missing = ['PUSH_RELAY_SECRET', 'FIREBASE_SERVICE_ACCOUNT'].filter((k) => !(env && env[k]));
  if (missing.length) {
    return json(503, { error: 'Push is not configured on this deployment.', missing });
  }
  if (!secretMatches(request.headers.get('X-Manna-Push-Secret') || '', expected)) {
    return json(401, { error: 'Not allowed.' });
  }

  let account;
  try {
    account = parseServiceAccount(env.FIREBASE_SERVICE_ACCOUNT);
  } catch (e) {
    return json(503, { error: `FIREBASE_SERVICE_ACCOUNT: ${e.message}` });
  }

  const input = readInput(await request.json().catch(() => null));
  if (typeof input === 'string') return json(400, { error: input });

  try {
    return json(200, await sendAll(account, input));
  } catch (e) {
    return json(502, { error: e.message || String(e) });
  }
}

export function onRequest() {
  return json(405, { error: 'POST only.' });
}
