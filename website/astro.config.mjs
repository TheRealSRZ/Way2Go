// @ts-check
import { defineConfig } from 'astro/config';

// `site` becomes the custom domain once the site moves to Cloudflare.
export default defineConfig({
  site: 'http://localhost:4321', // switch to 'https://way2go.fyi' when the site moves to Cloudflare
});
