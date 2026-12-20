// Small touches on every page: sections fade in as they scroll into view, cards light
// up under the pointer, and the header gains a backdrop once the page has scrolled.
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

const header = document.querySelector<HTMLElement>('.site-header');
if (header) {
  const onScroll = () => header.classList.toggle('is-scrolled', window.scrollY > 8);
  onScroll();
  window.addEventListener('scroll', onScroll, { passive: true });
}

const revealed = document.querySelectorAll<HTMLElement>('[data-reveal]');
// Sections start hidden only once this script runs, so the page reads fine without it.
// Sections already on screen show at once.
if (!reducedMotion && 'IntersectionObserver' in window) {
  for (const el of revealed) {
    if (el.getBoundingClientRect().top < window.innerHeight * 0.9) el.classList.add('is-visible');
  }
  document.documentElement.classList.add('reveal-ready');
}
if (reducedMotion || !('IntersectionObserver' in window)) {
  revealed.forEach((el) => el.classList.add('is-visible'));
} else {
  const io = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-visible');
          io.unobserve(entry.target);
        }
      }
    },
    { rootMargin: '0px 0px -10% 0px' },
  );
  revealed.forEach((el) => io.observe(el));
}

for (const card of document.querySelectorAll<HTMLElement>('[data-spotlight]')) {
  card.addEventListener('pointermove', (e) => {
    const r = card.getBoundingClientRect();
    card.style.setProperty('--mx', `${e.clientX - r.left}px`);
    card.style.setProperty('--my', `${e.clientY - r.top}px`);
  });
}
