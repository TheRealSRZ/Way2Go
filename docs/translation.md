# Translating Way2Go

The app speaks English and Bahasa Melayu (Malaysian, `ms`). The texts are in:

| File | What |
| --- | --- |
| `app/lib/l10n/app_en.arb` | English, the template. Notes for translators start with `@`. |
| `app/lib/l10n/app_ms.arb` | Bahasa Melayu, the same keys. |
| `app/android/app/src/main/res/values/strings.xml`, `values-ms/strings.xml` | The few texts Android shows by itself: notification settings and the lock screen. |

## Fix a word

1. Change the text in the `.arb` file. Keep everything in `{braces}`; you may move it.
2. In `app/`, run `flutter pub get` and `flutter test`. The Dart files next to the `.arb` files are
   generated and not in git.

The tests check that both files have the same keys and placeholders, that every text is used, that a
button named in a sentence is called what the button says, and that every screen fits in Malay on a
small phone with large text.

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

## Glossary

| English | Bahasa Melayu |
| --- | --- |
| accept / decline | terima / tolak |
| app | apl |
| cancel | batal; a transfer: batalkan |
| clear (a list) | kosongkan |
| device | peranti |
| file / folder | fail / folder |
| fingerprint (of a device) | cap jari peranti |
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
4. Add it to `app/test/language_test.dart` and `app/test/malay_layout_test.dart`, run the tests, and
   look at every screen.

## Decisions

- A phone or PC in another language gets English. That includes Indonesian: it is close to Malay, but
  many everyday words differ ("berkas" there, "fail" here). Indonesian users can choose Bahasa Melayu.
- The Windows installer is in English, because Inno Setup has no official Malay translation.
- Dates and times follow the language: "6:40 PTG" in Malay, or 24 hours where the phone or PC is set to
  that. Malaysian numbers use a decimal point, as English does.
