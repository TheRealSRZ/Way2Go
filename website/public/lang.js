// Runs before the page is first drawn. It picks the language: the one chosen in the menu before,
// or else the first of the browser's languages that the website has, or else English. Then
// src/scripts/language.ts shows it. Until that has happened the English text stays hidden, for
// 1.5 seconds at most.
(function () {
  var root = document.documentElement;
  // The codes in src/i18n/languages.ts. `npm run build` checks that they are the same.
  var codes = ['en', 'ms', 'zh-Hans', 'yue-Hant', 'nan-Hant', 'ta', 'fr', 'de', 'es'];

  function match(tag) {
    var parts = tag.toLowerCase().split('-');
    var language = parts[0];
    if (language === 'zh') {
      // Browsers in Hong Kong and Macau say zh-HK and zh-MO. zh-min-nan is an old tag for Hokkien.
      if (parts.indexOf('hk') > 0 || parts.indexOf('mo') > 0 || parts[1] === 'yue') return 'yue-Hant';
      if (parts[1] === 'nan' || parts[1] === 'min') return 'nan-Hant';
      // Any other Chinese, also in traditional characters: closer than English, as in the app.
      return 'zh-Hans';
    }
    for (var i = 0; i < codes.length; i++) {
      if (codes[i].split('-')[0] === language) return codes[i];
    }
    return '';
  }

  var code = '';
  try {
    code = localStorage.getItem('way2go-language') || '';
  } catch (e) {
    // Storage is blocked: use the browser's language.
  }
  if (codes.indexOf(code) < 0) {
    code = '';
    var wanted = navigator.languages || [navigator.language || 'en'];
    for (var i = 0; i < wanted.length && !code; i++) code = match(wanted[i]);
  }

  root.classList.add('has-script');
  root.setAttribute('data-start-language', code || 'en');
  if (code && code !== 'en') {
    root.classList.add('language-pending');
    setTimeout(function () {
      root.classList.remove('language-pending');
    }, 1500);
  }
})();
