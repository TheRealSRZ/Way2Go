# Translating Way2Go

The app speaks English, Bahasa Melayu (Malaysian, `ms`) and Mandarin in simplified characters (`zh`). The texts are in:

| File | What |
| --- | --- |
| `app/lib/l10n/app_en.arb` | English, the template. Notes for translators start with `@`. |
| `app/lib/l10n/app_ms.arb` | Bahasa Melayu, the same keys. |
| `app/lib/l10n/app_zh.arb` | Chinese, the same keys. |
| `app/android/app/src/main/res/values/strings.xml`, `values-ms/strings.xml`, `values-zh/strings.xml` | The few texts Android shows by itself: notification settings and the lock screen. |

## Fix a word

1. Change the text in the `.arb` file. Keep everything in `{braces}`; you may move it.
2. In `app/`, run `flutter pub get` and `flutter test`. The Dart files next to the `.arb` files are
   generated and not in git.

The tests check that all files have the same keys and placeholders, that every text is used, that a
button named in a sentence is called what the button says, and that every screen fits in Malay and Chinese on
a small phone with large text.

## Rules

- Write whole sentences. Never join pieces of text in code: word order differs between languages.
- Counts use an ICU plural in English. Malay needs one form: `{count} fail`.
- Speak to the user as "anda". Short, everyday words, as on a phone sold in Malaysia. No long dashes.
- Buttons say what they do: "Kosongkan sejarah", never "OK".
- Warnings about identity and codes keep their full meaning, even if they get longer.
- Keep notification titles short: Windows cuts them off at 63 characters, and a device name can take
  40 of those.
- Not translated: Way2Go, Wi-Fi, PIN, QR, Windows Firewall, names of crypto, device names, and error
  details that come from the core.
- Windows menus appear in the user's own Windows language. Way2Go names them in English, and the
  Malay text says so.

## Chinese

- Speak to the user as "你". Full-width punctuation: ，。：（）“”. A space between Chinese and Latin letters
  or numbers, but not next to full-width punctuation.
- Counts need one form: `{count} 个文件`. Devices are 台.
- Name buttons in “ ”, for example “设置”.
- Windows in Chinese has Chinese menus, so those are named in Chinese, with the English name behind it.

| English | 中文 |
| --- | --- |
| accept / decline | 接受 / 拒绝 |
| automatically | 自动 |
| device | 设备 |
| fingerprint (of a device) | 设备指纹 |
| hide / hidden (this device) | 隐藏 / 已隐藏 |
| history | 历史记录 |
| group (of devices) | 设备组 |
| hotspot | 热点 |
| identity | 身份 |
| nickname | 备注名 |
| notification area | 通知区域 |
| pair / re-pair | 配对 / 重新配对 |
| permission (of Android) | 权限 |
| queue | 队列, 排队 |
| secure storage | 安全存储 |
| transfer | 传输 |
| trust / trusted device | 信任 / 受信任的设备 |
| verification code | 验证码 |
| verify a device | 验证 |

## Malay glossary

| English | Bahasa Melayu |
| --- | --- |
| accept / decline | terima / tolak |
| app | apl |
| automatically | secara automatik |
| cancel | batal; a transfer: batalkan |
| clear (a list) | kosongkan |
| device | peranti |
| file / folder | fail / folder |
| fingerprint (of a device) | cap jari peranti |
| group (of devices) | kumpulan |
| hide / hidden (this device) | sembunyikan / tersembunyi |
| history | sejarah |
| home screen (of Way2Go) | skrin utama Way2Go |
| hotspot | hotspot |
| identity | identiti |
| keep running | biarkan berjalan |
| link | pautan |
| network | rangkaian |
| nickname | nama panggilan |
| notification / notification area | pemberitahuan / kawasan pemberitahuan |
| pair / re-pair | gandingkan / gandingkan semula |
| permission (of Android) | kebenaran |
| queue | giliran |
| quit | keluar |
| receive / receiving | terima / penerimaan |
| remove | alih keluar |
| scan (a code) | imbas |
| secure storage | storan selamat |
| send / sending | hantar / penghantaran |
| settings | tetapan |
| system default | lalai sistem |
| tap | ketik |
| transfer | pemindahan |
| trust / trusted device | percayai / peranti dipercayai |
| update | kemas kini |
| verification code | kod pengesahan |
| verify | sahkan |

## Add a language

1. Copy `app_en.arb` to `app_xx.arb`, set `@@locale`, drop the `@` notes and translate.
2. Add it to `AppLanguage` in `app/lib/src/l10n.dart`, with its name in that language.
3. Android: add `res/values-xx/strings.xml`, the language in `res/xml/locales_config.xml` and in
   `LANGUAGES` in `AppLanguage.kt`.
4. Add it to `app/test/language_test.dart` and `app/test/layout_test.dart`, run the tests, and
   look at every screen.

## Decisions

- A phone or PC in another language gets English. That includes Indonesian: it is close to Malay, but
  many everyday words differ ("berkas" there, "fail" here). Indonesian users can choose Bahasa Melayu.
- Every kind of Chinese gets the simplified characters, also in Taiwan and Hong Kong, because that is
  closer than English. Traditional characters would be a translation of their own.
- The Windows installer is in English, because Inno Setup has no official Malay translation.
- Dates and times follow the language: "6:40 PTG" in Malay, or 24 hours where the phone or PC is set to
  that. Malaysian numbers use a decimal point, as English does.

## The website

way2go.fyi has a language switcher with more languages than the app: English, Bahasa Melayu, Mandarin,
Cantonese, Hokkien, Tamil, French, German and Spanish. It changes the page in place and remembers the
choice in the browser's local storage. All languages load in the background once the page is done, so
the switch needs no reload and no wait. With the browser's Save-Data on, a language loads when someone
points at it. Until someone chooses, the page follows the browser's languages
(`website/public/lang.js`): Chinese from Hong Kong and Macau gets Cantonese, all other Chinese gets
Mandarin, and a language the website doesn't have gets English.

- English is the text in `website/src/pages`, `layouts` and `components`. The others are in
  `website/src/i18n/<code>.json`.
- An element with `data-i18n="key"` takes its text from there. `<0>text</0>` stands for its first child
  element (a link or bold text) with other text, `<0/>` for a child that stays as it is.
- When you change an English text, change it in every file too. When you add one, give it a new key.
  `npm run build` stops if a language misses a text, or has other placeholders than the rest, but it
  can't see that a translation is out of date.
- Where the app itself isn't translated (Tamil, French, German, Spanish), buttons of the app keep their
  English name, with the meaning in brackets.
- To add a language: add its file, its line in `website/src/i18n/languages.ts`, its code in
  `website/public/lang.js` and its flag in
  `website/public/flags`.
- Flags stand for a language here, not for everyone who speaks it: Hong Kong for Cantonese, Taiwan for
  Hokkien (written with the characters Taiwan recommends), India for Tamil.
