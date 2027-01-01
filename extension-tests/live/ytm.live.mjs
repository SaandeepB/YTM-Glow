// Plays a song on the REAL music.youtube.com (signed out, silent, in a visible window) with the
// unpacked extension, talking to the real Lumioke app if it's running.
//
//   node live/ytm.live.mjs [--video 5NV6Rdv1a3I] [--seconds 30] [--shot out.png]
//
// Exits non-zero unless the app connected, the track was read, and playback
// moved. Not part of `npm test`: it needs the network and depends on YouTube.
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { chromium } from 'playwright';

const { values } = parseArgs({
  options: {
    video: { type: 'string', default: '5NV6Rdv1a3I' },
    seconds: { type: 'string', default: '30' },
    shot: { type: 'string' },
  },
});
const extensionPath = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../extension');
const userDataDir = await mkdtemp(path.join(tmpdir(), 'ytm-glow-live-'));
const context = await chromium.launchPersistentContext(userDataDir, {
  channel: 'chromium',
  headless: false, // YouTube Music refuses headless browsers
  args: [`--disable-extensions-except=${extensionPath}`, `--load-extension=${extensionPath}`, '--disable-audio-output'],
});

let ok = false;
try {
  const worker = context.serviceWorkers()[0] ?? (await context.waitForEvent('serviceworker'));
  const page = await context.newPage();
  await page.goto(`https://music.youtube.com/watch?v=${values.video}`, { waitUntil: 'domcontentloaded' });
  const read = () => page.evaluate(() => {
    const video = document.querySelector('video');
    const meta = navigator.mediaSession.metadata;
    return {
      url: location.href,
      title: meta?.title ?? null,
      artist: meta?.artist ?? null,
      album: meta?.album ?? null,
      artwork: meta?.artwork?.map((a) => new URL(a.src).host) ?? [],
      position: video?.currentTime ?? null,
      duration: video?.duration ?? null,
      paused: video?.paused ?? null,
      ad: Boolean(document.querySelector('#movie_player.ad-showing, .ytmusic-player-bar .advertisement-badge')),
      source: (video?.currentSrc ?? '').split(':')[0],
    };
  });
  await page.waitForTimeout(6000);
  if ((await read()).paused !== false) await page.locator('#play-pause-button').first().click({ timeout: 5000 }).catch((e) => console.log('play click:', e.message.split('\n')[0]));
  else await page.keyboard.press('Shift'); // user activation for the audio tap
  await page.waitForTimeout(4000);
  const before = await read();
  await page.waitForTimeout(Number(values.seconds) * 1000);
  const after = await read();
  const link = await worker.evaluate(() => ({ connected: status.connected, port: status.port, tabs: ports.size, wantLevels: appConfig.wantLevels }));
  if (values.shot) await page.screenshot({ path: values.shot });
  console.log(JSON.stringify({ before, after, link }, null, 2));
  ok = link.connected && Boolean(after.title) && after.paused === false && after.position !== before.position; // an ad ending resets it
} finally {
  await context.close();
  await rm(userDataDir, { recursive: true, force: true });
}
console.log(ok ? 'PASS' : 'FAIL');
process.exit(ok ? 0 : 1);
