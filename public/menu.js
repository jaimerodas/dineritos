// The menu. On a computer it is open or shrunk to a bar, and the browser remembers which (a wide
// window has no button, and style.css shows it open whatever the class says). On a phone
// it is a drawer that starts closed on each page. The two states are two classes of <html>, and
// style.css does the rest. The script is in the <head> with no defer, so a page never paints the
// wrong one first.
const root = document.documentElement;
const wide = matchMedia('(min-width: 60rem)');

function show() {
  root.classList.toggle('menu-closed', localStorage.getItem('menu') === 'closed');
  const open = wide.matches ? !root.classList.contains('menu-closed') : root.classList.contains('menu-open');
  document.querySelector('.burger')?.setAttribute('aria-expanded', open);
}
function toggle() {
  if (wide.matches) localStorage.setItem('menu', root.classList.contains('menu-closed') ? 'open' : 'closed');
  else root.classList.toggle('menu-open');
  show();
}
show();
wide.addEventListener('change', show);
// Also when the back button brings a page from the cache, with its drawer as it was left.
window.addEventListener('pageshow', () => { root.classList.remove('menu-open'); show(); });
document.addEventListener('click', (event) => {
  // The header itself is the shade behind the drawer.
  if (event.target.closest('.burger') || (event.target.matches('.side') && root.classList.contains('menu-open'))) toggle();
});
document.addEventListener('keydown', (event) => {
  if (event.key !== 'Escape' || wide.matches || !root.classList.contains('menu-open')) return;
  toggle();
  document.querySelector('.burger').focus();
});
