---
paths:
  - "app/edits.rb"
  - "app/editors.rb"
  - "app/statements.rb"
  - "lib/ledger_edit.rb"
  - "lib/transaction_fields.rb"
  - "lib/beancount/**/*"
  - "lib/ledger_accounts.rb"
  - "lib/new_account.rb"
  - "public/editor.js"
  - "app/views/_code.erb"
  - "app/views/_edit_dialog.erb"
  - "app/views/editor.erb"
  - "app/views/file.erb"
  - "test/app/editors_test.rb"
  - "test/ledger_edit_test.rb"
  - "test/transaction_fields_test.rb"
  - "test/ledger_accounts_test.rb"
  - "test/new_account_test.rb"
  - "test/beancount/**/*"
---

# Editors (`app/edits.rb`, `lib/ledger_edit.rb`, `app/views/_code.erb`, `public/editor.js`)

One editor shows and edits Beancount text. It works in three places: Editar of a statement (and the read-only text of an investment statement), any ledger file at `/files/<path>`, and the edit dialog of one transaction. The dialog opens from a date in the journal or on a statement. The YAML editors (rules and `accounts.yaml`) use the same surface, with their own colors.

## The edit dialog (`app/views/_edit_dialog.erb`, `lib/transaction_fields.rb`)

The dialog has two tabs. It opens on Campos: Payee, Narración, and the account of each posting, with the rest of the posting's line (the amount, a cost, a price) next to it. The Beancount tab is the text editor, for the date, the flag, the amounts and a split.

- `GET /edit` gives `fields` when `TransactionFields.of` can read the block. Else (a `balance`, an `event`, a header with three strings) the dialog shows the text alone, with no tabs.
- Campos posts to the same `POST /edit`, with no `content`. `TransactionFields.apply` writes the fields into `original` with `Transaction#apply`. So a new narration keeps the first one in `source_desc`, as the rules do. A field as it was changes nothing. An empty account keeps the account. An empty payee removes the payee (`Header.render`).
- The save, the check, the 409 and the commit message are the ones of the text.
- A posting that can be divided has "Dividir", which adds a part under it (see Splits). The posting then shows what it keeps.
- A switch of tab fills the tab again from the server's block. So the tab that the person leaves loses its changes.
- The focus goes to the `Expenses:FIXME` account, or else to the last posting, with its text selected. Enter saves. In an account field with the list open, Enter picks the suggestion.
- The account fields use the editors' list, not a `<datalist>`, for its matching by segment (`ex:co:ca`). The list opens under the field, as wide as the field, and above it when the dialog has no room below.
- Payee has a native `<datalist>` of `LedgerAccounts.payees`: each payee of the ledger once, the most used first. The scan costs about 12 ms on the real ledger (142 payees). In Safari, while the list shows, the first Enter closes the list and the second Enter saves.

A `pre` shows the colored, numbered lines. In edit mode, a transparent textarea with the same font, padding and wrapping lies on top. The `pre` sets the height, so there is no scroll to sync. Three rules keep the caret on the text:

- Nothing inside `.surface` can change the height of a line. Use backgrounds and shadows, never borders or inline text. That is why an error message is a `title` and a list item.
- `BEANCOUNT_TOKEN` in `app/statements.rb` and its copy in `editor.js` must stay identical.
- Bold mono text is safe only in a weight that the page loads. `_head.erb` loads IBM Plex Mono at 400, 500 and 600, which all have the same width. A weight that is not loaded becomes a synthetic bold, which is wider and moves the caret. Add a new weight to the font URL first.

The save (`POST /edit`):

- `LedgerEdit` checks `file` and `line`. It compares real paths, so a symlink cannot lead out. A path outside the ledger, a file that does not exist, or a file that is not `.beancount`, is a 404. This is the trust boundary.
- `line` can point at any line of a transaction, and `LedgerEdit` walks back to its header. No `line` means the whole file.
- If the block no longer matches the `original` that the form sent, the answer is 409. A job or a pull changed the file.
- The save runs `Reports.check` before and after the write. It puts the file back and answers 422 only when the edit adds errors, counted by code and file. So a person can repair a ledger that has errors one edit at a time.
- A clean check commits and pushes. A git failure is 502, and the file stays saved and committed locally. In "Varios cambios" the save stops after the check, and the commit waits for "Guardar todo" (see `pending.md`).
- The save holds the ledger's lock from its first check to the push.
- The page of a tax document saves through `LedgerEdit` too (`app/factura_ligas.rb`, see `cfdi.md`): it writes one line of metadata in each transaction that the person ticked. `LedgerEdit#path` is the checked real path of the file, for that caller, which puts every file of one save back when a later one fails. `LedgerEdit.checked` is the check of a save, around a block that writes: one check before, one after, and `Invalid` for a new error. A save of the editors has it around its one write, and a save of links around every transaction (each a `LedgerEdit` with a checker that finds nothing).

rledger prints real paths. `Reports.ledger_file` makes them relative to the real path of `LEDGER_DIR`, because `bin/dev` gets to the ledger through a symlink.

The account autocomplete lists `LedgerAccounts.active`: the `open` lines minus the `close` lines, in every file that rledger reads (`LedgerFiles.all`). A name that only a rule uses, or a closed account, fails the check. The list opens only where an account goes (`BEANCOUNT_SPOT`, `RULES_SPOT` and `ACCOUNTS_SPOT` in `editor.js`). It is a script because a textarea cannot use a `<datalist>`.

## Splits (issue #17, December 2026)

"Dividir" takes a part out of one posting: an account and an amount. The posting keeps the rest, so the transaction balances and the person does no arithmetic. It is in Campos and in Revisar, on one writer, `Beancount::Splitting#split`. Before, a split was a hand edit of the text. The user's ledger had 35 of them in one account: salary rows with a receivable, and loan payments with interest. A rule cannot make them, because the amounts change each time.

- The person types the amount as a positive number. The part takes the sign and the currency of its posting. The amount must be more than zero and less than the posting, else the save is refused with the message of `SplitError`.
- A statement writes the classification posting with no amount (`Expenses:FIXME` alone). `divisible` gives such a posting the amount that it leaves out: the opposite of the others, when each of them is an account and an amount and all are in one currency. The split then writes both amounts.
- A posting with a cost, a price or a comment cannot be divided. Campos offers no "Dividir" there, and that split stays a hand edit.
- In a statement, the posting on the statement's own account cannot be divided (`whole_source` in `app/edits.rb`). It is the amount of the row, as the PDF has it, and a part of it on another account would break the balance of the account.
- Campos sends `split[<line>][][account|amount]`, and Revisar `choice[<line>][parts][][account|amount]`. A line with both fields empty is ignored. The parts go under their posting in the order of the form.
- In Revisar, the parts come out of the `Expenses:FIXME` posting. `ReviewRow#split_problem` tries them on a copy of the transaction, so a bad part is an error on its row, and nothing is written.
- A rule cannot hold a split. So a row with a part has no Regla, and the server ignores its box.
- The button of "A missing account" works on the account of a part.
- Nothing undoes a saved split but the Beancount tab. A "Quitar" must know which posting takes the amount back, and from the journal the dialog does not know which posting is the bank's side. The user decides after some weeks of use (December 2026).
- Sobrescribir loses a split, as it loses every edit.
- The amounts that the pages show while the person types (`showRest` in `reports.js`, `showKept` in `editor.js`) are for the person. The server does the real subtraction, with `BigDecimal`.

## An account in another currency (December 2026)

Every six months, three charges of the user's BBVA pay MetaSegura, whose `open` takes only USD. An account alone on such a row failed the check with rledger's `E5002`. Revisar and Campos now ask for the amount in that currency, and `Beancount::Splitting#exchange` writes `Assets:Meta  366.15 USD @@ 7,026.22 MXN`: the total is what the posting has, so the person types one number and the transaction balances.

- `LedgerAccounts.currencies` has the accounts whose `open` has one currency and no booking method. An account of lots (`"FIFO"`) is bought at a cost, which `@@` does not say, so it stays a hand edit.
- The field shows when the account takes one currency and the posting is in another. The page has the map in `data-currencies`, and the server decides again: it ignores the amount for any other account, because the form sends the hidden field too.
- Without the amount, the save is refused on that row or posting. The app never fills it in: a wrong guess would be hard to see.
- `366,15` is refused. Without its comma, it would be 36,615.
- With "Dividir", the account gets the rest: the parts come out first. A part cannot be in another currency.
- A rule cannot hold the amount, so the server ignores the Regla box of such a row.

## A missing account (issue #16, December 2026)

An account field can name an account that the ledger does not open. Revisar and Campos then say "No existe la cuenta X" and offer "Abrir la cuenta y guardar". Before, the person left the form, added the `open` line in a file editor, and came back.

- The words are in one place: `LedgerAccounts.missing` and `LedgerAccounts.closed_on`. Revisar checks each row before it writes. `Reports.check` puts the same words on rledger's `E1001` ("was never opened") and `E1003` ("inactive account"), so the errors page, the journal and the editors read the same. An `E1001` also has `account`, the name, which the button of Campos needs.
- The button sends the same form again, plus `open[]`, the name. The server opens only what `LedgerAccounts.openable?` takes: a name that matches `NewAccount::BEANCOUNT_ACCOUNT` and that no file ever opened. So a closed account ("La cuenta X se cerró el …") and a name that Beancount refuses get the message alone. The name goes into an `open` line, so this check is its trust boundary.
- The account must be in use: on a row of the form in Revisar, on a posting of the transaction in Campos. One click approves one account, the one that the button names.
- A save with two new accounts takes two clicks. The first click cannot save, because the other account is still missing. So the form keeps each approved account and sends it again: a hidden `open[]` in Revisar, where the row says "X se abre al guardar", and a field that `editor.js` adds in Campos. The second click opens both.
- `opening` (`app/edits.rb`) appends the line with `NewAccount.add_open_line`, where `/accounts/new` puts it, and then runs the save. A save that raises puts that file back. So the `open` and the change are one check, one commit and one push.
- The date is `NewAccount.open_date`: the first day of the month of the first posting, or of the month before when that posting is on the 1st (asked in December 2026). Beancount would take the day of the posting.
- The text editors have the message and no button. A person types the `open` line there, and a whole file has no one date.
