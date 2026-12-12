// The Firebase relay's helpers (functions/_push.js). A .js file, because
// tsconfig covers src/*.ts only and the Pages Functions are plain JS.
import { describe, expect, it } from 'vitest';
import { generateKeyPairSync, createVerify } from 'node:crypto';

import {
  buildMessage,
  isDeadToken,
  parseServiceAccount,
  readInput,
  secretMatches,
  sendAll,
  signJwt,
} from '../../../functions/_push.js';

const TOKEN = 'f'.repeat(40);

function account() {
  const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  return {
    account: {
      project_id: 'cmms-test',
      client_email: 'push@cmms-test.iam.gserviceaccount.com',
      private_key: privateKey.export({ type: 'pkcs8', format: 'pem' }),
    },
    publicKey,
  };
}

describe('secretMatches', () => {
  const secret = 'x'.repeat(32);
  it('accepts the exact secret', () => expect(secretMatches(secret, secret)).toBe(true));
  it('refuses another of the same length', () => expect(secretMatches('y'.repeat(32), secret)).toBe(false));
  it('refuses a prefix', () => expect(secretMatches(secret.slice(1), secret)).toBe(false));
  it('refuses everything when the configured secret is short', () =>
    expect(secretMatches('short', 'short')).toBe(false));
});

describe('readInput', () => {
  it('keeps distinct valid tokens and stringifies data', () => {
    const r = readInput({ tokens: [TOKEN, TOKEN, 'tiny', 5], title: ' New order ', body: 'b', data: { order: 'SO-1', n: 3 } });
    expect(r).toEqual({
      tokens: [TOKEN], title: 'New order', body: 'b', data: { order: 'SO-1', n: '3' }, tag: '', channel: 'new_orders', link: '',
    });
  });
  // 12 Dec 2026: item requests ring on their own channel and open the
  // dashboard's Item Requests page in a browser.
  it('takes a known channel and a link on this site only', () => {
    const r = readInput({ tokens: [TOKEN], title: 't', channel: 'item_requests', link: '/item-requests' });
    expect(r).toMatchObject({ channel: 'item_requests', link: '/item-requests' });
    expect(readInput({ tokens: [TOKEN], title: 't', channel: 'bogus' }).channel).toBe('new_orders');
    for (const link of ['https://evil.example/x', '//evil.example', 'javascript:alert(1)', 'item-requests']) {
      expect(readInput({ tokens: [TOKEN], title: 't', link }).link).toBe('');
    }
  });
  it('says what is missing', () => {
    expect(readInput(null)).toBe('Send a JSON object.');
    expect(readInput({ tokens: [], title: 't' })).toBe('No tokens.');
    expect(readInput({ tokens: [TOKEN], title: '  ' })).toBe('No title.');
  });
  it('refuses too many tokens', () => {
    const tokens = Array.from({ length: 101 }, (_, i) => `${TOKEN}${i}`);
    expect(readInput({ tokens, title: 't' })).toMatch(/At most/);
  });
});

describe('buildMessage', () => {
  it('rings on the new_orders channel at high priority, tagged by order', () => {
    const m = buildMessage(TOKEN, { title: 'T', body: 'B', data: { order: 'SO-1' }, tag: 'SO-1' });
    expect(m.message.token).toBe(TOKEN);
    expect(m.message.notification).toEqual({ title: 'T', body: 'B' });
    expect(m.message.android.priority).toBe('HIGH');
    expect(m.message.android.notification).toEqual({ channel_id: 'new_orders', sound: 'default', tag: 'SO-1' });
    expect(m.message.webpush).toBeUndefined();
  });
  it('an item request rings on its channel and opens its page in a browser', () => {
    const m = buildMessage(TOKEN, {
      title: 'T', body: 'B', data: { kind: 'item_request' }, tag: '', channel: 'item_requests', link: '/item-requests',
    });
    expect(m.message.android.notification.channel_id).toBe('item_requests');
    expect(m.message.webpush.fcm_options).toEqual({ link: '/item-requests' });
    expect(m.message.data).toEqual({ kind: 'item_request', link: '/item-requests' });
  });
});

describe('isDeadToken', () => {
  it('treats 404 and UNREGISTERED as gone', () => {
    expect(isDeadToken(404, {})).toBe(true);
    expect(isDeadToken(400, { error: { details: [{ errorCode: 'UNREGISTERED' }] } })).toBe(true);
    expect(isDeadToken(400, { error: { message: 'The registration token is not a valid FCM registration token' } })).toBe(true);
  });
  it('keeps the token on a server or quota error', () => {
    expect(isDeadToken(500, {})).toBe(false);
    expect(isDeadToken(429, { error: { details: [{ errorCode: 'QUOTA_EXCEEDED' }] } })).toBe(false);
  });
});

describe('parseServiceAccount', () => {
  const sa = { project_id: 'p', client_email: 'e', private_key: 'k' };
  it('reads JSON and base64 JSON', () => {
    expect(parseServiceAccount(JSON.stringify(sa))).toEqual(sa);
    expect(parseServiceAccount(btoa(JSON.stringify(sa)))).toEqual(sa);
  });
  it('is null when unset and throws when incomplete', () => {
    expect(parseServiceAccount('')).toBeNull();
    expect(() => parseServiceAccount('{"project_id":"p"}')).toThrow(/missing/);
  });
});

describe('signJwt', () => {
  it('signs an RS256 JWT that the public key verifies', async () => {
    const { account: a, publicKey } = account();
    const jwt = await signJwt(a, 1_000_000);
    const [h, c, s] = jwt.split('.');
    const claims = JSON.parse(Buffer.from(c, 'base64url').toString());
    expect(claims).toMatchObject({ iss: a.client_email, aud: 'https://oauth2.googleapis.com/token', iat: 1_000_000, exp: 1_003_600 });
    const ok = createVerify('RSA-SHA256').update(`${h}.${c}`).verify(publicKey, Buffer.from(s, 'base64url'));
    expect(ok).toBe(true);
  });
});

describe('sendAll', () => {
  it('counts sent, gone and failed tokens', async () => {
    const { account: a } = account();
    const gone = 'g'.repeat(40);
    const broken = 'b'.repeat(40);
    const calls = [];
    const fake = async (url, init) => {
      calls.push(url);
      if (url.includes('oauth2')) return new Response(JSON.stringify({ access_token: 'at', expires_in: 3600 }));
      const token = JSON.parse(init.body).message.token;
      if (token === gone) return new Response(JSON.stringify({ error: { details: [{ errorCode: 'UNREGISTERED' }] } }), { status: 404 });
      if (token === broken) return new Response(JSON.stringify({ error: { message: 'boom' } }), { status: 500 });
      expect(init.headers.Authorization).toBe('Bearer at');
      return new Response('{}');
    };
    const r = await sendAll(a, { tokens: [TOKEN, gone, broken], title: 't', body: 'b', data: {}, tag: '' }, fake);
    expect(r).toMatchObject({ sent: 1, dead: [gone], failed: 1 });
    expect(calls.filter((u) => u.includes('/projects/cmms-test/messages:send'))).toHaveLength(3);
  });
});
