const CACHE = 'spansend-web-v4';
const ASSETS = [
  './',
  './index.html',
  './app.html',
  './landing.css?v=1.0.2',
  './styles.css?v=1.0.2',
  './manifest.webmanifest',
  './icons/icon-192.png',
  './icons/icon-512.png',
  './js/site-config.js?v=1.0.2',
  './js/crypto.js?v=1.0.2',
  './js/mqtt.js?v=1.0.2',
  './js/rtc.js?v=1.0.2',
  './js/transfers.js?v=1.0.2',
  './js/client.js?v=1.0.2',
  './js/billing.js?v=1.0.2',
  './js/qr.js?v=1.0.2',
  './js/app.js?v=1.0.2',
];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(ASSETS)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys().then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (e) => {
  if (e.request.method !== 'GET') return;
  const url = new URL(e.request.url);
  if (url.origin !== location.origin) return;
  e.respondWith(
    fetch(e.request)
      .then((res) => {
        if (res.ok) {
          const copy = res.clone();
          caches.open(CACHE).then((c) => c.put(e.request, copy));
        }
        return res;
      })
      .catch(() => caches.match(e.request))
  );
});
