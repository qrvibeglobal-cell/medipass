/* VUKA Ver.1.0.23 — structural Driver ID and body-level fixed workspace navigation. */
const CACHE_NAME = 'vuka-ver-1-0-23-driver-id-nav-structural';
const APP_SHELL = [
  './', './index.html', './VUKA_V1_FINAL.html', './manifest.webmanifest',
  './logo.png', './driver-logo.png', './lead-logo.png',
  './icons/icon-180.png', './icons/icon-192.png', './icons/icon-512.png', './icons/icon-512-maskable.png',
  './SUPABASE_SETUP.sql', './ENTRY_FLOW_MIGRATION.sql', './PASSENGER_EXPERIENCE_MIGRATION.sql',
  './VUKA_V1_FINAL_MIGRATION.sql', './VUKA_SMART_METER_MIGRATION.sql',
  './VUKA_SMART_METER_GPS_FARE_V1_18.sql', './VUKA_DRIVER_STAGE_INVITE_MIGRATION.sql',
  './VUKA_STAGE_INVITE_AUTO_VERIFY_V1_19.sql', './VUKA_STAGE_INVITE_AUTO_VERIFY_V1_20.sql'
];
self.addEventListener('install', event => {
  event.waitUntil(caches.open(CACHE_NAME).then(cache => cache.addAll(APP_SHELL)).then(() => self.skipWaiting()));
});
self.addEventListener('message', event => {
  if (event.data && event.data.type === 'SKIP_WAITING') self.skipWaiting();
});
self.addEventListener('activate', event => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys.filter(key => key.startsWith('vuka-') && key !== CACHE_NAME).map(key => caches.delete(key))))
      .then(() => self.clients.claim())
  );
});
self.addEventListener('fetch', event => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin) return;
  if (request.mode === 'navigate') {
    event.respondWith(
      fetch(request, {cache:'no-store'}).then(response => {
        if (response && response.ok) {
          const copy = response.clone();
          caches.open(CACHE_NAME).then(cache => cache.put('./index.html', copy));
        }
        return response;
      }).catch(() => caches.match('./index.html').then(cached => cached || caches.match('./VUKA_V1_FINAL.html')))
    );
    return;
  }
  event.respondWith(
    caches.match(request).then(cached => cached || fetch(request).then(response => {
      if (response && response.ok && response.type === 'basic') {
        const copy = response.clone();
        caches.open(CACHE_NAME).then(cache => cache.put(request, copy));
      }
      return response;
    }))
  );
});
