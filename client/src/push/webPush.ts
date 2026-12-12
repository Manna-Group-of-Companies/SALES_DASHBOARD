/**
 * Browser notifications for the accounts staff (12 Dec 2026, the user): when
 * a manager approves an item request it is theirs to create in SAP, and this
 * rings their browser through Firebase - the same Firebase project and relay
 * that rings the managers' phones (app/server/push_item_request.py,
 * functions/_push.js).
 *
 * The browser's Firebase token goes to ERPNext through manna_push_register
 * with platform "web", exactly as a phone's does; ERPNext decides who is rung.
 * public/push-sw.js draws the notification and opens Item Requests on a tap.
 *
 * Off, and silent, unless the Firebase web app's config and its Web Push key
 * are set (VITE_FIREBASE_* in .env.production). They are public values: they
 * name the project, they grant nothing.
 */
import { initializeApp, type FirebaseApp } from 'firebase/app';
import { deleteToken, getMessaging, getToken, isSupported, onMessage } from 'firebase/messaging';
import { callMethod } from '@/api/client';

const env = import.meta.env;
const config = {
  apiKey: env.VITE_FIREBASE_API_KEY,
  projectId: env.VITE_FIREBASE_PROJECT_ID || 'cmms-f172a',
  messagingSenderId: env.VITE_FIREBASE_MESSAGING_SENDER_ID,
  appId: env.VITE_FIREBASE_APP_ID,
};
const vapidKey = env.VITE_FIREBASE_VAPID_KEY;

/**
 * The roles whose browser is rung: the accounts staff for item requests, and
 * from 12 Dec 2026 the production managers for every order that reaches
 * their Production Queue (app/server/push_production.py).
 */
export const WEB_PUSH_ROLES = ['accounts_staff', 'production_manager'];

export const webPushConfigured = () =>
  Boolean(config.apiKey && config.messagingSenderId && config.appId && vapidKey);

/** What the switch on Item Requests shows. */
export type WebPushState = 'unavailable' | 'off' | 'on' | 'blocked';

export async function webPushState(role: string | undefined): Promise<WebPushState> {
  if (!role || !WEB_PUSH_ROLES.includes(role) || !webPushConfigured()) return 'unavailable';
  if (typeof Notification === 'undefined' || !('serviceWorker' in navigator)) return 'unavailable';
  if (!(await isSupported().catch(() => false))) return 'unavailable';
  if (Notification.permission === 'denied') return 'blocked';
  if (Notification.permission === 'granted' && localStorage.getItem(TOKEN_KEY)) return 'on';
  return 'off';
}

const TOKEN_KEY = 'manna.webPushToken';
let app: FirebaseApp | null = null;
let listening = false;

async function tokenForThisBrowser(): Promise<string> {
  app ??= initializeApp(config, 'manna-web-push');
  const registration = await navigator.serviceWorker.register('/push-sw.js');
  const messaging = getMessaging(app);
  const token = await getToken(messaging, { vapidKey, serviceWorkerRegistration: registration });
  if (!listening) {
    listening = true;
    // With the page open and in front the service worker is not asked, so
    // the page draws it - through the worker, so a click behaves the same.
    onMessage(messaging, (m) => {
      const title = m.notification?.title;
      if (!title) return;
      void registration.showNotification(title, {
        body: m.notification?.body,
        tag: m.data?.request,
        icon: '/favicon.svg',
        data: { link: m.data?.link || '/item-requests' },
      });
    });
  }
  return token;
}

/**
 * Asks the browser for permission (call from a click: browsers refuse a
 * prompt nobody asked for) and tells ERPNext where to ring it.
 */
export async function turnOnWebPush(): Promise<WebPushState> {
  const permission = await Notification.requestPermission();
  if (permission !== 'granted') return permission === 'denied' ? 'blocked' : 'off';
  const token = await tokenForThisBrowser();
  await callMethod('/api/method/manna_push_register', {
    action: 'register',
    token,
    platform: 'web',
    app_version: 'dashboard',
  });
  localStorage.setItem(TOKEN_KEY, token);
  return 'on';
}

/**
 * On each sign-in of a login already turned on: the token can change, and
 * ERPNext keeps the newest. Never throws.
 */
export async function refreshWebPush(role: string | undefined): Promise<void> {
  try {
    if ((await webPushState(role)) !== 'on') return;
    const token = await tokenForThisBrowser();
    await callMethod('/api/method/manna_push_register', {
      action: 'register',
      token,
      platform: 'web',
      app_version: 'dashboard',
    });
    localStorage.setItem(TOKEN_KEY, token);
  } catch {
    /* tried again next time */
  }
}

/**
 * On sign-out, before the session goes: this browser stops ringing for the
 * login that is leaving. Best effort, and quick.
 */
export async function forgetWebPush(): Promise<void> {
  const token = localStorage.getItem(TOKEN_KEY);
  localStorage.removeItem(TOKEN_KEY);
  if (!token) return;
  await Promise.race([
    (async () => {
      try {
        await callMethod('/api/method/manna_push_register', { action: 'unregister', token });
        if (app) await deleteToken(getMessaging(app));
      } catch {
        /* the relay drops a dead token on its own */
      }
    })(),
    new Promise((r) => setTimeout(r, 5000)),
  ]);
}
