/**
 * The invented web the marketing captures are taken on. One local server
 * answers for every `*.example.com`, `*.example.org` and `*.example.net`
 * address: the browser is pointed at it as its HTTP proxy, so addresses in the
 * sidebar read like real ones while nothing leaves the machine. Every name,
 * title and address here is invented.
 */
import type { IncomingMessage, ServerResponse } from 'node:http';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { Resvg } from '@resvg/resvg-js';

interface Site {
  name: string;
  color: string;
  /** Titles by path; anything else gets a title made from the path. */
  pages: Record<string, string>;
}

const SITES: Record<string, Site> = {
  'mail.example.com': { name: 'Harbour Mail', color: '#2563EB', pages: { '/inbox': 'Inbox – Harbour Mail' } },
  'calendar.example.com': { name: 'Calendar', color: '#DC2626', pages: { '/week': 'Calendar – this week' } },
  'chat.example.com': { name: 'Team chat', color: '#7C3AED', pages: { '/general': '# general – Team chat' } },
  'music.example.net': { name: 'Tidewater Music', color: '#DB2777', pages: { '/library': 'Your library – Tidewater', '/player': 'Harbour Lights – Tidewater' } },
  'podcast.example.org': { name: 'Longform Radio', color: '#EA580C', pages: { '/episode-112': 'Episode 112: Lighthouses – Longform Radio' } },
  'maps.example.org': { name: 'Maps', color: '#059669', pages: { '/': 'Maps' } },
  'notes.example.com': { name: 'Notes', color: '#CA8A04', pages: { '/': 'Notes', '/talks': 'Conference talk ideas' } },
  'docs.example.com': { name: 'Northwind Docs', color: '#0EA5E9', pages: { '/roadmap': 'Roadmap 2027 – Northwind Docs', '/q1-goals': 'Q1 goals – Northwind Docs', '/hiring': 'Hiring plan – Northwind Docs', '/launch-checklist': 'Launch checklist – Northwind Docs' } },
  'tracker.example.com': { name: 'Tracker', color: '#4F46E5', pages: { '/board': 'Sprint 48 board – Tracker', '/issue/1042': 'Sync stalls after sleep · #1042' } },
  'ci.example.com': { name: 'Pipelines', color: '#16A34A', pages: { '/pipelines': 'Build pipelines' } },
  'developer.example.org': { name: 'Developer', color: '#0F766E', pages: { '/api': 'API reference' } },
  'design.example.org': { name: 'Design', color: '#E11D48', pages: { '/system': 'Design system', '/style': 'Style guide' } },
  'wiki.example.com': { name: 'Wiki', color: '#64748B', pages: { '/': 'Team wiki – Home' } },
  'blog.example.org': { name: 'Field Notes', color: '#9333EA', pages: { '/2026/calm-interfaces': 'Calm interfaces – Field Notes' } },
  'news.example.org': { name: 'The Morning Ledger', color: '#B45309', pages: { '/': 'The Morning Ledger', '/city/harbour-bridge': 'Harbour bridge reopens – The Morning Ledger' } },
  'recipes.example.net': { name: 'Pantry', color: '#F97316', pages: { '/weeknight': 'Weeknight dinners – Pantry', '/sourdough': 'Sourdough starter – Pantry', '/squash-soup': 'Winter squash soup – Pantry' } },
  'bank.example.com': { name: 'Bank', color: '#1D4ED8', pages: { '/accounts': 'Accounts – Bank' } },
  'run.example.org': { name: 'Stride', color: '#65A30D', pages: { '/log': 'Running log – Stride' } },
  'travel.example.org': { name: 'Wayfare', color: '#0891B2', pages: { '/lisbon': 'Lisbon in four days – Wayfare' } },
  'portfolio.example.com': { name: 'Portfolio', color: '#111827', pages: { '/': 'Ines Duarte – Portfolio' } },
  'board.example.net': { name: 'Board', color: '#A855F7', pages: { '/autumn': 'Autumn moodboard' } },
  'type.example.org': { name: 'Type foundry', color: '#78716C', pages: { '/specimens': 'Specimens – Type foundry' } },
  'shop.example.com': { name: 'Outfitters', color: '#D97706', pages: { '/jackets': 'Rain jackets – Outfitters' } },
};

const escape = (text: string): string => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

function titleFor(site: Site | undefined, host: string, path: string): string {
  const known = site?.pages[path];
  if (known) return known;
  const words = decodeURIComponent(path).replace(/^\/|\/$/g, '').replace(/[-/]/g, ' ').trim();
  const name = site?.name ?? host;
  return words ? `${words.charAt(0).toUpperCase()}${words.slice(1)} – ${name}` : name;
}

function favicon(site: Site | undefined, host: string): string {
  const letter = (site?.name ?? host).charAt(0).toUpperCase();
  const color = site?.color ?? '#64748B';
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><rect width="32" height="32" rx="8" fill="${color}"/><text x="16" y="22.5" font-family="Helvetica, Arial, sans-serif" font-size="18" font-weight="700" text-anchor="middle" fill="#fff">${letter}</text></svg>`;
}

const LOREM = [
  'The harbour team spent the week tidying the edges: the sync engine now pauses cleanly when a laptop sleeps, and picks up where it left off when it wakes.',
  'We wrote down what we learned along the way, so the next person who opens this page does not have to learn it again.',
  'Nothing here is final. Leave a note in the margin if something reads wrong, and we will fold it into the next revision.',
];

/** A quiet tone, as in the end-to-end harness: enough for the browser to call the tab audible, too quiet to bother anyone. */
function tone(): Buffer {
  const rate = 8000;
  const samples = rate * 60;
  const wav = Buffer.alloc(44 + samples * 2);
  wav.write('RIFF', 0);
  wav.writeUInt32LE(36 + samples * 2, 4);
  wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16);
  wav.writeUInt16LE(1, 20);
  wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(rate, 24);
  wav.writeUInt32LE(rate * 2, 28);
  wav.writeUInt16LE(2, 32);
  wav.writeUInt16LE(16, 34);
  wav.write('data', 36);
  wav.writeUInt32LE(samples * 2, 40);
  for (let i = 0; i < samples; i++) wav.writeInt16LE(Math.round(Math.sin((i * 2 * Math.PI * 330) / rate) * 90), 44 + i * 2);
  return wav;
}

function page(host: string, path: string): string {
  const site = SITES[host];
  const title = titleFor(site, host, path);
  const color = site?.color ?? '#64748B';
  const name = site?.name ?? host;
  const player = path === '/player' || path.startsWith('/episode');
  const article = LOREM.map((text) => `<p>${escape(text)}</p>`).join('');
  const peekLink = host === 'wiki.example.com' ? '<p class="cta">Further reading: <a id="outbound" href="http://blog.example.org/2026/calm-interfaces">Calm interfaces, on Field Notes</a></p>' : '';
  const banner = host === 'news.example.org' ? '<div id="subscribe-banner">Subscribe for unlimited reading – first month free</div>' : '';
  const media = player
    ? `<div class="player"><div class="cover"></div><div><strong>${escape(title.split(' – ')[0] ?? title)}</strong><br><span>${escape(name)}</span></div></div>
       <audio id="audio" src="/tone.wav" loop autoplay></audio>
       <script>
         navigator.mediaSession.metadata = new MediaMetadata({ title: ${JSON.stringify(title.split(' – ')[0] ?? title)}, artist: ${JSON.stringify(host.startsWith('music') ? 'The Quiet Tides' : 'Longform Radio')} });
         navigator.mediaSession.setActionHandler('nexttrack', () => {});
         navigator.mediaSession.setActionHandler('previoustrack', () => {});
       </script>`
    : '';
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>${escape(title)}</title>
<link rel="icon" href="/favicon.png" type="image/png" sizes="64x64">
<meta name="color-scheme" content="light dark">
<style>
  :root { --accent: ${color}; --bg: #ffffff; --ink: #1f2933; --muted: #6b7280; --card: #f5f6f8; }
  @media (prefers-color-scheme: dark) { :root { --bg: #15171c; --ink: #e6e8ec; --muted: #9aa1ad; --card: #1f2229; } }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--bg); color: var(--ink); font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif; }
  header { display: flex; align-items: center; gap: 12px; padding: 16px 40px; border-bottom: 1px solid color-mix(in srgb, var(--ink) 10%, transparent); }
  .logo { width: 28px; height: 28px; border-radius: 8px; background: var(--accent); color: #fff; display: grid; place-items: center; font-weight: 700; }
  nav { margin-left: auto; display: flex; gap: 20px; color: var(--muted); font-size: 14px; }
  main { display: grid; grid-template-columns: minmax(0, 1fr) 280px; gap: 40px; max-width: 1100px; margin: 0 auto; padding: 48px 40px; }
  h1 { font-size: 36px; line-height: 1.2; margin: 0 0 16px; letter-spacing: -0.01em; }
  .lede { color: var(--muted); font-size: 19px; margin-bottom: 28px; }
  aside .card { background: var(--card); border-radius: 14px; padding: 18px 20px; margin-bottom: 16px; }
  aside .bar { height: 8px; border-radius: 4px; background: color-mix(in srgb, var(--accent) 35%, transparent); margin: 10px 0; }
  .hero { height: 220px; border-radius: 16px; margin: 8px 0 28px; background: linear-gradient(135deg, var(--accent), color-mix(in srgb, var(--accent) 40%, #ffffff)); }
  a { color: var(--accent); }
  .cta { font-weight: 600; }
  #subscribe-banner { background: #fde68a; color: #422006; padding: 14px 40px; font-weight: 600; }
  .player { display: flex; gap: 16px; align-items: center; background: var(--card); padding: 16px; border-radius: 14px; margin-bottom: 24px; }
  .cover { width: 72px; height: 72px; border-radius: 10px; background: linear-gradient(135deg, var(--accent), #111827); }
</style></head>
<body>${banner}
<header><span class="logo">${escape(name.charAt(0))}</span><strong>${escape(name)}</strong><nav><span>Home</span><span>Explore</span><span>Saved</span><span>Account</span></nav></header>
<main><article><h1>${escape(title.split(' – ')[0] ?? title)}</h1><p class="lede">An invented page on ${escape(host)}, served on this machine for Lifeboat’s screenshots.</p>${media}<div class="hero"></div>${article}${peekLink}${article}</article>
<aside><div class="card"><strong>On this page</strong><div class="bar" style="width:80%"></div><div class="bar" style="width:60%"></div><div class="bar" style="width:70%"></div></div><div class="card"><strong>Related</strong><div class="bar" style="width:90%"></div><div class="bar" style="width:50%"></div></div></aside></main>
</body></html>`;
}

export interface DemoSite {
  /** The proxy's address, for `--proxy-server`. */
  proxy: string;
  close(): Promise<void>;
}

/** Starts the server. It answers only for the invented hosts and refuses anything else, including HTTPS. */
export async function startDemoSite(): Promise<DemoSite> {
  const wav = tone();
  const server = createServer((request: IncomingMessage, response: ServerResponse) => {
    let target: URL;
    try {
      target = new URL(request.url ?? '/', `http://${request.headers.host ?? 'localhost'}`);
    } catch {
      response.writeHead(400).end();
      return;
    }
    const host = target.hostname;
    if (!/\.example\.(com|org|net)$/.test(host) && !/^example\.(com|org|net)$/.test(host)) {
      response.writeHead(403, { 'content-type': 'text/plain' }).end('Only the invented example sites are served here.');
      return;
    }
    if (target.pathname === '/favicon.png' || target.pathname === '/favicon.ico') {
      // A PNG: the browser keeps raster icons for the pages it has visited, which is what Lifeboat shows for saved items.
      const png = new Resvg(favicon(SITES[host], host), { fitTo: { mode: 'width', value: 64 } }).render().asPng();
      response.writeHead(200, { 'content-type': 'image/png', 'cache-control': 'max-age=3600', 'content-length': String(png.length) }).end(png);
      return;
    }
    if (target.pathname === '/tone.wav') {
      response.writeHead(200, { 'content-type': 'audio/wav', 'content-length': String(wav.length) }).end(wav);
      return;
    }
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }).end(page(host, target.pathname));
  });
  // HTTPS through the proxy would need a tunnel: refused, so nothing is ever fetched from outside.
  server.on('connect', (_request, socket) => socket.end('HTTP/1.1 403 Forbidden\r\n\r\n'));
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  return {
    proxy: `127.0.0.1:${(server.address() as AddressInfo).port}`,
    close: () => new Promise((resolve) => server.close(() => resolve())),
  };
}
