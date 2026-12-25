/* Mi Artista Virtual v3.2 — service worker offline · © 2026 Héctor Valencia */
const VERSION = "v3.2";
const CACHE = "mi-artista-virtual-" + VERSION;
const SHELL = [".", "index.html", "descarga.html", "privacidad.html", "terminos.html",
  "eliminacion-datos.html", "manifest.webmanifest",
  "icons/icon-192.png", "icons/icon-512.png", "icons/maskable-512.png", "icons/apple-touch-icon.png"];
self.addEventListener("install", event => {
  event.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL)).catch(() => {}));
});
self.addEventListener("activate", event => {
  event.waitUntil(caches.keys()
    .then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});
self.addEventListener("message", event => {
  if (event.data === "SKIP_WAITING") self.skipWaiting();
});
self.addEventListener("fetch", event => {
  if (event.request.method !== "GET") return;
  // Red primero para recibir versiones nuevas; caché como respaldo sin internet.
  event.respondWith(
    fetch(event.request).then(res => {
      const copy = res.clone();
      caches.open(CACHE).then(c => c.put(event.request, copy)).catch(() => {});
      return res;
    }).catch(() => caches.match(event.request, {ignoreSearch: true}))
  );
});
