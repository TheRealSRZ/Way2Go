// Runs before the page is first drawn. If another language was chosen earlier, the English text
// stays hidden until src/scripts/language.ts has replaced it, or for 1.5 seconds at most.
(function () {
  var root = document.documentElement;
  root.classList.add('has-script');
  try {
    var saved = localStorage.getItem('way2go-language');
    if (saved && saved !== 'en') {
      root.classList.add('language-pending');
      setTimeout(function () {
        root.classList.remove('language-pending');
      }, 1500);
    }
  } catch (e) {
    // Storage is blocked: the page starts in English.
  }
})();
