// The languages of the website. Each one except English has a file next to this one, named
// after its code. English is the text in the pages themselves. See docs/translation.md.
export interface Language {
  /** BCP 47 code: the file name, and the page's lang attribute. */
  code: string;
  /** The language's name in that language. */
  name: string;
  /** The name in English, for people who can't read it. */
  english: string;
  /** File name in public/flags. */
  flag: string;
}

export const languages: Language[] = [
  { code: 'en', name: 'English', english: 'English', flag: 'gb' },
  { code: 'ms', name: 'Bahasa Melayu', english: 'Malay', flag: 'my' },
  { code: 'zh-Hans', name: '普通话', english: 'Mandarin', flag: 'cn' },
  { code: 'yue-Hant', name: '廣東話', english: 'Cantonese', flag: 'hk' },
  { code: 'nan-Hant', name: '福建話', english: 'Hokkien', flag: 'tw' },
  { code: 'ta', name: 'தமிழ்', english: 'Tamil', flag: 'in' },
  { code: 'fr', name: 'Français', english: 'French', flag: 'fr' },
  { code: 'de', name: 'Deutsch', english: 'German', flag: 'de' },
  { code: 'es', name: 'Español', english: 'Spanish', flag: 'es' },
];
