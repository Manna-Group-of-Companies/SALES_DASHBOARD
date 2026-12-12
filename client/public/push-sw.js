/*
 * The dashboard's push service worker (12 Dec 2026): draws a Firebase
 * notification with the page closed or in the background, and opens the page
 * it is about on a click. Registered by src/push/webPush.ts. It has no fetch
 * handler on purpose, so it never stands between the dashboard and its own
 * requests: push and clicks only.
 *
 * A Firebase message arrives as { notification: {title, body}, data: {...} }.
 */
self.addEventListener('push', (event) => {
  let msg = {};
  try {
    msg = event.data ? event.data.json() : {};
  } catch (e) {
    msg = {};
  }
  const n = msg.notification || {};
  const data = msg.data || {};
  if (!n.title) return;
  // One notification per item request, or per order reaching production.
  const tag = data.request || data.order || undefined;
  event.waitUntil(
    Promise.all([
      self.registration.showNotification(n.title, {
        body: n.body || '',
        tag,
        // Rings again when the same request moves on, and stays until it is
        // clicked or closed: accounts may be away from the screen.
        renotify: Boolean(tag),
        requireInteraction: true,
        silent: false,
        icon: '/favicon.svg',
        data: { link: data.link || '/item-requests' },
      }),
      // A browser plays no sound of a notification's own, so any open
      // dashboard tab plays one (src/push/chime.ts).
      self.clients
        .matchAll({ type: 'window', includeUncontrolled: true })
        .then((wins) => wins.forEach((w) => w.postMessage({ type: 'manna-push' })))
        .catch(() => undefined),
    ]),
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const raw = (event.notification.data && event.notification.data.link) || '/item-requests';
  // A path on this site only.
  const link = /^\/(?!\/)/.test(raw) ? raw : '/item-requests';
  const url = new URL(link, self.location.origin).href;
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((wins) => {
      const open = wins.find((w) => new URL(w.url).origin === self.location.origin);
      if (!open) return self.clients.openWindow(url);
      return open
        .focus()
        .then((w) => w.navigate(url))
        .catch(() => self.clients.openWindow(url));
    }),
  );
});

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));
