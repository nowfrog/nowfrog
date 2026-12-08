const CACHE_NAME = 'nowmovies-v2';
const ASSETS = [
  './',
  './index.html',
  './scripts.js',
  './styles.css',
  './stats.html',
  './site.webmanifest',
  './favicon.ico',
  './apple-touch-icon.png',
];

self.addEventListener('install', e => {
  // Cache assets one by one so a single missing file cannot abort the install.
  e.waitUntil(
    caches.open(CACHE_NAME).then(c =>
      Promise.all(ASSETS.map(a => c.add(a).catch(() => null)))
    )
  );
  self.skipWaiting();
});

self.addEventListener('activate', e => {
  e.waitUntil(
    caches.keys().then(keys =>
      Promise.all(keys.filter(k => k !== CACHE_NAME).map(k => caches.delete(k)))
    )
  );
  self.clients.claim();
});

self.addEventListener('fetch', e => {
  // Only GET requests are cached; POSTs (admin actions) go straight to the network.
  if (e.request.method !== 'GET') return;

  const url = new URL(e.request.url);

  // API and admin calls: network only
  if (url.pathname.includes('update_list.php') || url.pathname.includes('/admin/')) {
    e.respondWith(fetch(e.request));
    return;
  }

  // List JSON files: network first, cache fallback (for offline viewing)
  if (url.pathname.endsWith('.json') && url.pathname.includes('/liste/')) {
    e.respondWith(
      fetch(e.request)
        .then(r => {
          const clone = r.clone();
          caches.open(CACHE_NAME).then(c => c.put(e.request, clone));
          return r;
        })
        .catch(() => caches.match(e.request))
    );
    return;
  }

  // TMDB images: network first, cache fallback
  if (url.hostname.includes('tmdb.org') || url.pathname.includes('/screenshots/')) {
    e.respondWith(
      fetch(e.request)
        .then(r => {
          if (r.ok) {
            const clone = r.clone();
            caches.open(CACHE_NAME).then(c => c.put(e.request, clone));
          }
          return r;
        })
        .catch(() => caches.match(e.request))
    );
    return;
  }

  // App shell: network first (new code is picked up at once), cache fallback when offline
  e.respondWith(
    fetch(e.request)
      .then(res => {
        if (res.ok) {
          const clone = res.clone();
          caches.open(CACHE_NAME).then(c => c.put(e.request, clone));
        }
        return res;
      })
      .catch(() =>
        caches.match(e.request).then(r => {
          if (r) return r;
          if (e.request.mode === 'navigate') return caches.match('./index.html');
          return undefined;
        })
      )
  );
});
