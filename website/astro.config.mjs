// @ts-check
import { defineConfig } from 'astro/config';

// The site is served from a Cloudflare Worker on this domain (see wrangler.jsonc).
export default defineConfig({
  site: 'https://way2go.fyi',
  vite: {
    build: {
      // Scripts always become files of their own, so the Content-Security-Policy in
      // public/_headers can forbid inline ones.
      assetsInlineLimit: 0,
      // three.js is one ~580 kB chunk (145 kB gzipped), loaded only after the page is idle.
      chunkSizeWarningLimit: 650,
    },
  },
});
