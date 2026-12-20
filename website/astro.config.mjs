// @ts-check
import { defineConfig } from 'astro/config';

// The site is served from a Cloudflare Worker on this domain (see wrangler.jsonc).
export default defineConfig({
  site: 'https://way2go.fyi',
});
