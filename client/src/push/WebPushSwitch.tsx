/**
 * The accounts staff's way to turn on browser notifications for item
 * requests (12 Dec 2026). A browser shows its permission prompt only for a
 * click, so this is a button, not something done on load. Nothing at all for
 * anyone else, or when Firebase's web config is not set.
 *
 * Firebase is loaded only here, so it stays out of the first page load.
 */
import { useEffect, useState } from 'react';
import { Alert, Button } from '@/components/ui';
import type { WebPushState } from './webPush';

export function WebPushSwitch({ role }: { role: string | undefined }) {
  const [state, setState] = useState<WebPushState>('unavailable');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    import('./webPush')
      .then(async (m) => {
        const s = await m.webPushState(role);
        if (live) setState(s);
        if (s === 'on') await m.refreshWebPush(role);
      })
      .catch(() => undefined);
    return () => {
      live = false;
    };
  }, [role]);

  const turnOn = async () => {
    setBusy(true);
    setError(null);
    try {
      const m = await import('./webPush');
      setState(await m.turnOnWebPush());
    } catch (e) {
      setError(e instanceof Error && e.message ? e.message : 'Could not turn notifications on.');
    } finally {
      setBusy(false);
    }
  };

  if (state === 'off') {
    const production = role === 'production_manager';
    return (
      <Alert
        tone="info"
        title={production ? 'Get a notification when an order comes in' : 'Get a notification when a request is approved'}
        actions={
          <Button variant="primary" loading={busy} onClick={turnOn}>
            Turn on notifications
          </Button>
        }
      >
        {production
          ? 'This browser will ring, with a sound, when a manager approves an order for your unit, even with the dashboard closed.'
          : 'This browser will ring when a manager approves an item request, even with the dashboard closed.'}
        {error && <div className="tiny">{error}</div>}
      </Alert>
    );
  }
  if (state === 'blocked') {
    return (
      <Alert tone="warn" title="Notifications are blocked">
        This browser blocks notifications from the dashboard. Allow them in the site settings (the icon beside the
        address), then reload.
      </Alert>
    );
  }
  return null;
}
