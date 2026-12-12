/**
 * The sound a browser notification makes (12 Dec 2026, the user: "create a
 * sound in the notification").
 *
 * A browser cannot give a notification a sound of its own: `sound` is in the
 * spec and no browser plays it, so a notification on its own rings with
 * whatever Windows does for Chrome, which is often nothing. So
 * public/push-sw.js tells every open dashboard tab when it draws one, and the
 * tab plays this. With no tab open, the Windows sound is all there is.
 *
 * Made here rather than shipped as a file: two short tones, nothing to load.
 * Never throws; a browser that will not play audio before a click on the page
 * stays quiet.
 */

let ctx: AudioContext | null = null;

export function playChime(): void {
  try {
    const Ctx = window.AudioContext ?? (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
    if (!Ctx) return;
    ctx ??= new Ctx();
    void ctx.resume();
    const start = ctx.currentTime + 0.02;
    [
      { f: 880, at: 0 },
      { f: 1318.5, at: 0.18 },
    ].forEach(({ f, at }) => {
      const osc = ctx!.createOscillator();
      const gain = ctx!.createGain();
      osc.type = 'sine';
      osc.frequency.value = f;
      gain.gain.setValueAtTime(0.0001, start + at);
      gain.gain.exponentialRampToValueAtTime(0.35, start + at + 0.02);
      gain.gain.exponentialRampToValueAtTime(0.0001, start + at + 0.45);
      osc.connect(gain).connect(ctx!.destination);
      osc.start(start + at);
      osc.stop(start + at + 0.5);
    });
  } catch {
    /* no sound, the notification still shows */
  }
}

let listening = false;

/** Plays the chime whenever the push worker says it drew a notification. */
export function listenForPushChime(): void {
  if (listening || typeof navigator === 'undefined' || !('serviceWorker' in navigator)) return;
  listening = true;
  navigator.serviceWorker.addEventListener('message', (e: MessageEvent) => {
    if (e.data && e.data.type === 'manna-push') playChime();
  });
}
