// The language switcher. It replaces the texts of the page in place, without loading it again,
// and remembers the choice in this browser. All languages load in the background once the page is
// done, so a choice shows at once.
//
// English is the text in the HTML. Elements with data-i18n="key" take their text from
// src/i18n/<code>.json. In a translation, <0>text</0> stands for the element's first child
// element with other text, <1>text</1> for the second, and <0/> for a child kept as it is.
// So links, bold text and icons live only in the page, and a translation can't add any HTML.
import { languages } from '../i18n/languages';

type Texts = Record<string, string>;

const STORAGE_KEY = 'way2go-language';
const files = import.meta.glob<string>('../i18n/*.json', { query: '?url', import: 'default', eager: true });
const attributes = [
  ['data-i18n-label', 'aria-label'],
  ['data-i18n-content', 'content'],
] as const;

const root = document.documentElement;

const loaded = new Map<string, Promise<Texts>>();

/** The texts of a language. Each file loads once per page. A load that failed can be tried again. */
function load(code: string, priority: RequestPriority = 'auto'): Promise<Texts> {
  let texts = loaded.get(code);
  if (!texts) {
    texts =
      code === 'en'
        ? Promise.resolve({})
        : fetch(files[`../i18n/${code}.json`], { priority }).then((response) => {
            if (!response.ok) throw new Error(`${response.status} for ${code}`);
            return response.json() as Promise<Texts>;
          });
    loaded.set(code, texts);
    texts.catch(() => loaded.delete(code));
  }
  return texts;
}

/** Loads every language ahead of the choice, so that picking one changes the page at once. */
function loadAll() {
  const { connection } = navigator as Navigator & { connection?: { saveData?: boolean } };
  if (connection?.saveData) return;
  for (const { code } of languages) void load(code, 'low').catch(() => {});
}

// The English page, as it was before the first change.
const elements = [...document.querySelectorAll<HTMLElement>('[data-i18n]')].map((el) => ({
  el,
  key: el.dataset.i18n!,
  english: [...el.childNodes],
  children: [...el.children],
}));
const labels = attributes.flatMap(([source, target]) =>
  [...document.querySelectorAll(`[${source}]`)].map((el) => ({
    el,
    key: el.getAttribute(source)!,
    target,
    english: el.getAttribute(target) ?? '',
  })),
);

function translate(text: string, children: Element[]): Node[] {
  const nodes: Node[] = [];
  let end = 0;
  for (const match of text.matchAll(/<(\d+)(?:\/>|>(.*?)<\/\1>)/gs)) {
    nodes.push(document.createTextNode(text.slice(end, match.index)));
    end = match.index + match[0].length;
    const child = children[Number(match[1])]?.cloneNode(true);
    if (child) {
      if (match[2] !== undefined) child.textContent = match[2];
      nodes.push(child);
    }
  }
  nodes.push(document.createTextNode(text.slice(end)));
  return nodes;
}

/** Shows the page in `texts`. A text that is missing there stays in English. */
function show(code: string, texts: Texts) {
  for (const { el, key, english, children } of elements) {
    const text = texts[key];
    el.replaceChildren(...(text === undefined ? english : translate(text, children)));
    if (text === undefined && code !== 'en') el.lang = 'en';
    else el.removeAttribute('lang');
  }
  for (const { el, key, target, english } of labels) el.setAttribute(target, texts[key] ?? english);
  root.lang = code;
}

const switcher = document.querySelector<HTMLElement>('[data-language]');
const button = switcher?.querySelector<HTMLButtonElement>('.language-button');
const menu = switcher?.querySelector<HTMLElement>('[role="menu"]');
const items = [...(menu?.querySelectorAll<HTMLButtonElement>('[data-code]') ?? [])];

function showChoice(code: string) {
  const language = languages.find((l) => l.code === code);
  const flag = switcher?.querySelector<HTMLImageElement>('[data-language-flag]');
  const name = switcher?.querySelector<HTMLElement>('[data-language-name]');
  if (!language || !flag || !name) return;
  flag.src = `/flags/${language.flag}.svg`;
  name.textContent = language.name;
  name.lang = language.code;
  for (const item of items) item.setAttribute('aria-checked', String(item.dataset.code === code));
}

let latest = 0;
async function choose(code: string): Promise<boolean> {
  const request = ++latest;
  try {
    const texts = await load(code);
    // Another language was picked while this one was loading.
    if (request !== latest) return false;
    show(code, texts);
    showChoice(code);
    return true;
  } catch {
    // The file didn't load, for example without a connection: the page keeps its language.
    return false;
  }
}

function saveChoice(code: string) {
  try {
    localStorage.setItem(STORAGE_KEY, code);
  } catch {
    // Storage is blocked: the choice lasts until the next page.
  }
}

// The Back button can bring this page back as it was left, in the language of that moment.
window.addEventListener('pageshow', (e) => {
  if (!e.persisted) return;
  try {
    const code = localStorage.getItem(STORAGE_KEY);
    if (code && code !== root.lang && languages.some((l) => l.code === code)) void choose(code);
  } catch {
    // Storage is blocked: there is no choice to follow.
  }
});

// public/lang.js picked it: the earlier choice, or else the browser's language. The browser's
// language is not saved, so the page keeps following it until someone uses the menu.
const start = root.dataset.startLanguage;
if (start && start !== 'en') {
  void choose(start).then(() => {
    root.classList.remove('language-pending');
    // The texts have other lengths now, so go to the linked section again.
    try {
      if (location.hash) document.getElementById(decodeURIComponent(location.hash.slice(1)))?.scrollIntoView();
    } catch {
      // A broken link, such as #%: there is no section to go to.
    }
  });
} else {
  root.classList.remove('language-pending');
}

if (switcher && button && menu) {
  // Once the page itself is done, or earlier when someone reaches for the menu.
  const whenIdle = () =>
    'requestIdleCallback' in window ? requestIdleCallback(loadAll, { timeout: 2000 }) : setTimeout(loadAll, 200);
  if (document.readyState === 'complete') whenIdle();
  else window.addEventListener('load', whenIdle, { once: true });
  button.addEventListener('pointerenter', loadAll);
  button.addEventListener('focus', loadAll);

  const open = (focus: number) => {
    menu.hidden = false;
    button.setAttribute('aria-expanded', 'true');
    items[(focus + items.length) % items.length].focus();
  };
  const close = (refocus: boolean) => {
    menu.hidden = true;
    button.setAttribute('aria-expanded', 'false');
    if (refocus) button.focus();
  };
  const checked = () => Math.max(0, items.findIndex((i) => i.getAttribute('aria-checked') === 'true'));

  button.addEventListener('click', () => (menu.hidden ? open(checked()) : close(false)));
  button.addEventListener('keydown', (e) => {
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
    e.preventDefault();
    open(checked());
  });
  menu.addEventListener('keydown', (e) => {
    const current = items.indexOf(document.activeElement as HTMLButtonElement);
    const target = { ArrowDown: current + 1, ArrowUp: current - 1, Home: 0, End: items.length - 1 }[e.key];
    if (target !== undefined) {
      e.preventDefault();
      items[(target + items.length) % items.length].focus();
    } else if (e.key === 'Escape') {
      close(true);
    }
  });
  // Clicks elsewhere and the Tab key close the menu.
  switcher.addEventListener('focusout', (e) => {
    if (!menu.hidden && e.relatedTarget && !switcher.contains(e.relatedTarget as Node)) close(false);
  });
  document.addEventListener('pointerdown', (e) => {
    if (!menu.hidden && !switcher.contains(e.target as Node)) close(false);
  });
  for (const item of items) {
    // With Save-Data on, only the language someone points at loads ahead.
    const loadThis = () => void load(item.dataset.code!).catch(() => {});
    item.addEventListener('pointerenter', loadThis);
    item.addEventListener('focus', loadThis);
    item.addEventListener('click', async () => {
      const code = item.dataset.code!;
      close(true);
      if (await choose(code)) saveChoice(code);
    });
  }
}
