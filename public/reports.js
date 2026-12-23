// Fold and unfold the account tree. A parent row's name is a button; opening it
// shows its direct children, closing it hides the whole subtree and resets it.
document.addEventListener('click', (event) => {
  const button = event.target.closest('button.fold');
  if (!button) return;
  const row = button.closest('tr');
  const open = button.getAttribute('aria-expanded') !== 'true';
  const prefix = `${row.dataset.account}:`;
  const childDepth = Number(row.dataset.depth) + 1;
  button.setAttribute('aria-expanded', open);
  for (const other of row.parentElement.querySelectorAll('tr')) {
    if (!other.dataset.account.startsWith(prefix)) continue;
    other.hidden = !open || Number(other.dataset.depth) !== childDepth;
    if (!open) other.querySelector('button.fold')?.setAttribute('aria-expanded', 'false');
  }
});

// The period menu and the journal's chart menu submit their GET form on change:
// choosing an option is the submit.
document.addEventListener('change', (event) => {
  if (event.target.matches('select[name="period"], select[name="chart"]')) event.target.form.requestSubmit();
});

// A button that waits on the server (the classifier, S3) says so, and its form takes no second
// click. The back button can bring the page back from the cache as it was left, so it resets there.
document.addEventListener('submit', (event) => {
  const button = event.submitter;
  if (!button?.dataset.busy) return;
  button.dataset.idle = button.textContent;
  button.textContent = button.dataset.busy;
  button.form.inert = true;
});
// Revisar: ⌘↩ (Ctrl+↩ off a Mac) saves from any field, through Guardar so that it says so.
document.querySelector('form.review')?.addEventListener('keydown', (event) => {
  if (event.key !== 'Enter' || !(event.metaKey || event.ctrlKey)) return;
  event.preventDefault();
  event.currentTarget.requestSubmit(event.currentTarget.querySelector('button.primary'));
});
// Revisar: what the Cuenta of a row keeps after its parts, while it has one. The server does the
// real subtraction: this one is for the person to check the amounts before the save.
function showRest(row) {
  const rest = row.querySelector('.rest');
  const amounts = [...row.querySelectorAll('.part .amount')];
  const taken = amounts.reduce((sum, input) => sum + (Number(input.value.replace(/[, ]/g, '')) || 0), 0);
  rest.hidden = amounts.length === 0;
  rest.querySelector('data').textContent = (Number(rest.dataset.whole) - taken)
    .toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}
// Revisar: the amount in the currency of an account that does not take the row's (MetaSegura, in
// USD). The field shows only for such an account, and it is empty until the person types.
function showForeign(row) {
  const field = row.querySelector('.foreign');
  const currency = JSON.parse(row.closest('form').dataset.currencies)[row.querySelector('input.account').value.trim()];
  field.hidden = !currency || currency === field.dataset.from;
  field.placeholder = `Monto en ${currency}`;
  field.setAttribute('aria-label', `Monto en ${currency} de ${field.dataset.of}`);
}
// Revisar: a suggested account goes into the Cuenta of its row. Dividir adds a part under the
// fields of its row, from the row's <template>, and Quitar takes that part away.
document.querySelector('form.review')?.addEventListener('click', (event) => {
  const row = event.target.closest('li');
  const guess = event.target.closest('button.guess');
  if (guess) {
    row.querySelector('input.account').value = guess.dataset.account;
    showForeign(row);
  }
  if (event.target.closest('button.divide')) {
    row.querySelector('.parts').append(row.querySelector('template').content.cloneNode(true));
    row.querySelector('.part:last-child input').focus();
    showRest(row);
  }
  const part = event.target.closest('button.undivide')?.closest('.part');
  if (part) {
    part.remove();
    showRest(row);
  }
});
document.querySelector('form.review')?.addEventListener('input', (event) => {
  if (event.target.matches('.part .amount')) showRest(event.target.closest('li'));
  if (event.target.matches('.account')) showForeign(event.target.closest('li'));
});
// A save that the server refused comes back with its parts.
document.querySelectorAll('form.review li:has(.part)').forEach(showRest);
document.querySelectorAll('form.review li').forEach(showForeign);
// The Bandeja's sheets: a button with data-sheet opens its dialog, and Cancelar (data-close) closes it.
// On the document, because poll.js replaces the list. Descartar (data-confirm) shows the button after
// it, which discards. Closing resets the fields, as Cancelar promises, and asks again next time.
document.addEventListener('click', (event) => {
  const opener = event.target.closest('[data-sheet]');
  if (opener) document.getElementById(opener.dataset.sheet).showModal();
  event.target.closest('[data-close]')?.closest('dialog').close();
  const ask = event.target.closest('[data-confirm]');
  if (ask) [ask.hidden, ask.nextElementSibling.hidden] = [true, false];
});
document.addEventListener('close', (event) => {
  event.target.querySelector?.('form')?.reset();
  const ask = event.target.querySelector?.('[data-confirm]');
  if (ask) [ask.hidden, ask.nextElementSibling.hidden] = [false, true];
}, true);
// A sheet that the server refused opens again, with its message and the fields as they were sent.
document.querySelector('dialog[data-open]')?.showModal();
window.addEventListener('pageshow', () => {
  for (const button of document.querySelectorAll('button[data-idle]')) {
    button.textContent = button.dataset.idle;
    button.form.inert = false;
    delete button.dataset.idle;
  }
});
