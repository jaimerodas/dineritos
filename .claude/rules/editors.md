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

One editor shows and edits Beancount text: Editar of a statement, `/files/<path>`, and the edit dialog of one transaction. The YAML editors use the same surface.

## The surface

A `pre` shows the colored lines, and a transparent textarea with the same font, padding and wrapping lies on top. Three rules keep the caret on the text:

- Nothing inside `.surface` can change the height of a line. Use backgrounds and shadows, never borders or inline text.
- `BEANCOUNT_TOKEN` in `app/statements.rb` and its copy in `editor.js` must stay identical. An account can have accents (`\p{L}`), so never write `\w` for one.
- Use bold mono text only in a weight that `_head.erb` loads (400, 500 and 600). A synthetic bold is wider and moves the caret.

The autocomplete lists `LedgerAccounts.active`, only where an account goes (`BEANCOUNT_SPOT`, `RULES_SPOT` and `ACCOUNTS_SPOT`).

## The edit dialog (`_edit_dialog.erb`, `lib/transaction_fields.rb`)

- It has two tabs: Campos (payee, narration, accounts) and Beancount (the text). A block that `TransactionFields.of` cannot read, such as a `balance`, shows the text alone.
- Campos posts to the same `POST /edit`, with no `content`. `TransactionFields.apply` writes the fields into `original`, so the first narration stays in `source_desc`, as with the rules. An empty account keeps the account. An empty payee removes the payee.
- A switch of tab drops the changes of the tab that the person leaves.

## The save (`POST /edit`)

- `LedgerEdit` is the trust boundary of `file` and `line`: it compares real paths, and a path outside the ledger, a missing file, or a file that is not `.beancount` is a 404. `line` can be any line of a transaction. No `line` means the whole file.
- A block that no longer matches `original` is a 409.
- `Reports.check` runs before and after the write. The file goes back, with a 422, only when the edit adds errors, so a person can repair a broken ledger one edit at a time.
- A git failure is a 502, and the file stays saved and committed locally.
- The save holds the ledger's lock from the first check to the push.
- `LedgerEdit.checked` is that check around a block, for a save of many transactions (see `cfdi.md`).
- rledger prints real paths, and `bin/dev` reaches the ledger through a symlink. `Reports.ledger_file` makes the paths relative.

## Splits (`Beancount::Splitting#split`)

"Dividir", in Campos and in Revisar, takes an account and a positive amount out of one posting, and the posting keeps the rest.

- `divisible` gives the amount of a posting that states none (`Expenses:FIXME` alone). A posting with a cost, a price or a comment cannot be divided.
- The posting on the statement's own account cannot be divided (`whole_source`): it is the row of the PDF, and the balance needs it.
- A rule cannot hold a split, so the server ignores the Regla box of a divided row.
- Nothing undoes a saved split but the Beancount tab, and Sobrescribir loses it.
- The amounts that the page shows while the person types are only for the person. The server subtracts with `BigDecimal`.

## An account in another currency (`Beancount::Splitting#exchange`)

When the `open` of an account takes one other currency (`LedgerAccounts.currencies`), the form asks for the amount in it, and the save writes `366.15 USD @@ 7,026.22 MXN`.

- An account with a booking method (`"FIFO"`) is bought at a cost, so it stays a hand edit.
- The server decides again if the account needs the amount, because the form sends the hidden field too. Without the amount, the save is refused. The app never guesses it.
- `366,15` is refused: without its comma, it would be 36,615.
- With "Dividir", this account gets the rest. A part cannot be in another currency. The Regla box is ignored.

## A missing account

"Abrir la cuenta y guardar" sends the form again with `open[]`, the name.

- `LedgerAccounts.openable?` is the trust boundary, because the name goes into an `open` line: it must match `NewAccount::BEANCOUNT_ACCOUNT`, and no file ever opened it. The account must also be in use in the form.
- One click approves one account. The form keeps the approved ones, so a save with two new accounts takes two clicks.
- `opening` adds the `open` line and then runs the save, as one check and one commit. It puts the file back when the save raises.
- The date of an `Expenses` or `Income` account is `Categories::OPENED_ON`, so an older statement can use it. For another account it is the first day of the month of the first posting, or of the month before when that posting is on the 1st (`NewAccount.open_date`).
- The words of the errors are in one place, `LedgerAccounts.missing` and `.closed_on`. `Reports.check` puts them on rledger's `E1001` and `E1003`.
- The text editors have the message and no button.
