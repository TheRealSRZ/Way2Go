/// Characters that take up no space or look like an empty space: format characters (zero-width
/// joiners, direction marks), variation selectors, accents set as separate characters and the
/// Hangul fillers.
final _unseen = RegExp(
  r'[\p{Cc}\p{Cf}\p{Co}\p{Cs}\u0300-\u036F\u115F\u1160\u17B4\u17B5\u180B-\u180F'
  r'\u2800\u3164\uFE00-\uFE0F\uFFA0\u{E0100}-\u{E01EF}]',
  unicode: true,
);

final _spaces = RegExp(r'\s+');

/// Letters of other alphabets, and digits, that look like a small Latin letter in most fonts,
/// from Unicode's confusables list (UTS #39). Keys are lower case.
const _lookalikes = {
  // Digits and signs. `i` counts as `l`, because a capital I looks like one.
  '0': 'o', '1': 'l', 'i': 'l', '|': 'l',
  // Latin.
  'ı': 'l', 'ɩ': 'l', 'ǀ': 'l', 'ɑ': 'a', 'ɡ': 'g', 'ſ': 'f',
  // Cyrillic.
  'а': 'a', 'в': 'b', 'с': 'c', 'ԁ': 'd', 'е': 'e', 'һ': 'h', 'н': 'h',
  'і': 'l', 'ӏ': 'l', 'ј': 'j', 'к': 'k', 'м': 'm', 'о': 'o', 'р': 'p',
  'ԛ': 'q', 'г': 'r', 'ѕ': 's', 'т': 't', 'ѵ': 'v', 'ԝ': 'w', 'х': 'x',
  'у': 'y', 'ү': 'y',
  // Greek.
  'α': 'a', 'β': 'b', 'ϲ': 'c', 'ε': 'e', 'η': 'n', 'ι': 'l', 'κ': 'k',
  'μ': 'm', 'ν': 'v', 'ο': 'o', 'ρ': 'p', 'τ': 't', 'υ': 'u', 'χ': 'x',
  'γ': 'y', 'ζ': 'z',
  // Armenian.
  'օ': 'o', 'ո': 'n', 'ս': 'u', 'հ': 'h', 'ց': 'g', 'զ': 'q',
};

/// Reduces a device name to what a person sees at a glance, so that two names that are easy to
/// mistake for each other get the same key: no invisible characters, one kind of space, no upper
/// case, and look-alike letters of other alphabets as Latin ones.
///
/// Only for comparing names. Never show the result, and never trust a device for its name.
String nameKey(String name) {
  final key = StringBuffer();
  final visible = name
      .replaceAll(_spaces, ' ')
      .replaceAll(_unseen, '')
      .toLowerCase()
      // Lower case can bring accents of its own (İ).
      .replaceAll(_unseen, '');
  for (final rune in visible.runes) {
    // Full-width forms (Ａ) are plain ASCII, moved.
    final plain = rune >= 0xFF01 && rune <= 0xFF5E ? rune - 0xFEE0 : rune;
    final char = String.fromCharCode(plain).toLowerCase();
    key.write(_lookalikes[char] ?? char);
  }
  return key.toString().replaceAll(_spaces, ' ').trim();
}
