// A page with something in progress follows it with no reload. A reload flashed, jumped to the top
// and started the orbit again. Every few seconds the page fetches itself and swaps the parts that
// changed. The server decides when to stop: the fresh page has no <meta name="poll">.
const every = Number(document.querySelector('meta[name="poll"]').content) * 1000;

// What the person types or submits wins: the page stops, and the submit leads on. A sheet (a dialog)
// is different: the page only holds still while it is open, because closing it resets what was typed.
let touched = false;
document.addEventListener('input', (event) => { if (!event.target.closest('dialog')) touched = true; });
document.addEventListener('submit', () => { touched = true; });
const still = () => document.hidden || document.querySelector('dialog[open]');

// Only the children that changed, so a longer log or a new status leaves the rest, and its orbit, as it is.
function swap(old, fresh) {
  const next = [...fresh.children];
  if (old.children.length !== next.length) return old.replaceWith(fresh);
  [...old.children].forEach((child, i) => {
    if (child.outerHTML !== next[i].outerHTML) child.replaceWith(next[i]);
  });
}

async function poll() {
  if (touched) return;
  if (!still()) {
    try {
      const response = await fetch(location.href, { cache: 'no-store' });
      // The session ended, or the page is gone: a reload shows what the server says.
      if (response.redirected || !response.ok) return location.reload();
      const page = new DOMParser().parseFromString(await response.text(), 'text/html');
      if (touched) return; // the person typed while the request ran
      // A sheet opened while the request ran: the next tick tries again, so the page never stops stale.
      if (!still()) {
        // The counts of the menu (a corrida can add an error) and the page. The menu stays open or
        // closed: that is on <html>, and the button itself keeps its state.
        for (const selector of ['.burger', '#menu nav', 'main']) swap(document.querySelector(selector), page.querySelector(selector));
        if (!page.querySelector('meta[name="poll"]')) return;
      }
    } catch {
      // A deploy or a lost connection: the next tick tries again.
    }
  }
  setTimeout(poll, every);
}
setTimeout(poll, every);
