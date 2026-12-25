// Checks the translations against the built pages: every language has exactly the texts the pages
// use, with the same placeholders. Runs at the end of `npm run build`.
import { readdirSync, readFileSync } from 'node:fs';

const dist = new URL('../dist/', import.meta.url);
const i18n = new URL('../src/i18n/', import.meta.url);

const used = new Set();
for (const file of readdirSync(dist, { recursive: true })) {
  if (!file.endsWith('.html')) continue;
  const html = readFileSync(new URL(file.replaceAll('\\', '/'), dist), 'utf8');
  for (const [, key] of html.matchAll(/\sdata-i18n(?:-label|-content)?="([^"]+)"/g)) used.add(key);
}

const problems = [];
if (used.size === 0) problems.push('No texts with data-i18n found in dist/.');
const placeholders = (text) => (text.match(/<\/?\d+\/?>/g) ?? []).sort().join(' ');
const files = readdirSync(i18n).filter((f) => f.endsWith('.json'));
const all = files.map((file) => [file, JSON.parse(readFileSync(new URL(file, i18n), 'utf8'))]);
const [firstFile, first] = all[0];
for (const [file, texts] of all) {
  for (const key of used) if (!texts[key]) problems.push(`${file}: missing "${key}"`);
  for (const key of Object.keys(texts)) {
    if (!used.has(key)) problems.push(`${file}: "${key}" is not used on any page`);
    else if (first[key] && placeholders(texts[key]) !== placeholders(first[key])) {
      problems.push(`${file}: "${key}" has other placeholders than ${firstFile}`);
    }
  }
}

if (problems.length) {
  console.error(problems.join('\n'));
  process.exit(1);
}
console.log(`Translations: ${files.length} languages, ${used.size} texts, all complete.`);
