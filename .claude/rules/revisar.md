---
paths:
  - "app/statements.rb"
  - "app/review.rb"
  - "app/suggest.rb"
  - "app/rows.rb"
  - "lib/statement_rows.rb"
  - "lib/statement_review.rb"
  - "lib/review_row.rb"
  - "lib/suggestions.rb"
  - "prompts/suggest/**/*"
  - "public/reports.js"
  - "app/views/statement.erb"
  - "app/views/_txn.erb"
  - "app/views/_review_part.erb"
  - "test/app/statements_test.rb"
  - "test/app/review_test.rb"
  - "test/statement_rows_test.rb"
  - "test/suggestions_test.rb"
---

# The statement page and Revisar

- All pages of one account are under `/accounts/<Key>`. A statement has three views, each at its own URL: Ver at `/accounts/<Key>/<YYMM>` (the movements), Revisar at `…/review` and Editar at `…/beancount/edit` (the text in the editor). `…/beancount`, the read-only text until November 2026, redirects to Editar, so a bookmark still works. The route constraints in `app/statements.rb` keep `config` and `rules` out of the period segment.

## Statement page (`app/statements.rb`)

The page reads the `.beancount` file, not the JSON. The JSON is fixed at job time, but the rules, the edit dialog and hand edits change the file. `StatementRows` takes the amount from the source posting (on `beancount_account`, or on an account of a Multi). The other postings are the classification, and `Expenses:FIXME` means unclassified.

- Ver, Revisar and Editar are three views, each at its own URL. The server renders only the current view.
- Revisar shows only while a row has exactly one `Expenses:FIXME`, the rows that Revisar can take. A split with several FIXME postings is a hand edit, in Editar.
- Editar opens the editor at once. Its Cancelar and a save go back to Ver. The month and the arrows keep the person in Editar, and they leave an unsaved edit without a warning.
- Ver shows each movement as the row of the journal (`_txn.erb`, `app/rows.rb`), but the row does not fold: it is a plain block with no glyph (`fold: false`). The headline is the payee and the narration, with the amount of the row in its color: orange for a charge, green for a payment.
- Under the headline is where the money went: one line for each posting that is not on the statement's account. The page names that account, so no row does (December 2026: the line said the same thing on each row).
- The one account of a row shows no amount, because it takes the whole row and the headline has the number. A split shows each amount in the sign of the ledger (`StatementRows.posting` gives the amount that the file leaves out). So does one account whose number is not the headline's, as in another currency.
- A statement with more than one account (a Multi) names the account of each row first, muted, with no amount. So does a row with no posting on the account (`StatementRows.named`).
- Only a transaction with `source_desc` has the bank's description apart from the headline. It is folded: the headline of such a row is the summary of a `<details class="peek">`, with a ▸ after its words, and the description opens under it, over the postings. The glyph is after the words, not before, so each row starts on the same edge. In 2026, 31 % of the rows of the user's statements have one (40 % on AMEX), and each was one more line. The fold is native: no script, and no memory of what was open.
- A narration that is still the bank's shows whole in the headline, with its RFC and /REF part small and muted.
- A row whose transaction names a tax document (`cfdi:`) says "Factura:" under its postings, with a link to each document (see `cfdi.md`).
- A row with an `Expenses:FIXME` posting says "sin clasificar" on its headline and has one "Hacer regla" inside.
- An amount has no `+`. The minus sign and the color say which side it is.
- Revisar keeps its own row, with the bank's description as the headline, because the person classifies from it. A split row there shows each account with what it takes of the row's amount, in the sign of the row (`StatementRows.shares`).
- The date of a movement opens the edit dialog on that transaction (see Editors). So a person can classify one movement without a rule.
- `beancount_html` colors the text with one regex over the escaped text. A line that matches nothing stays plain, so a hand edit never breaks the page. There is no highlighting library.

For the other pipelines, Ver shows the extraction summary, "N sin clasificar", and the Beancount text read only. They have no Revisar.

## Revisar (`app/review.rb`, `lib/statement_review.rb`)

Revisar shows the unclassified rows of one statement as one form. A row is a transaction with one `Expenses:FIXME` posting, a `!` row included. Each row has Cuenta, Payee, Narración and a Regla box. Before Revisar, each classification and each rule was a commit and a push of a few seconds, so 36 rows took minutes of waiting.

Revisar is a mode. The month is plain text, with no menu and no arrows, so nothing leaves the form by accident. In the title row, "Sugerir cuentas" (see Guesses), "Aplicar reglas" and Cancelar (back to Ver) take the place of the toggle. "Aplicar reglas" shows only when the rules file exists. It returns to Revisar while rows are left, else to Ver.

- One save applies every row, adds the new rules, and runs the account's rules, old and new, on the rows that the person did not fill. Then it runs one `Reports.check` (through `LedgerEdit`, on the whole file), one commit and one push, `Revisión <Key> YYMM`. In "Varios cambios" the commit waits (see `pending.md`). On a scratch ledger with a local remote, a save takes 0.6 s.
- An empty field changes nothing. A row with no account stays unclassified, and the rules run on it.
- The rules never run on a row that the person filled. The AMAZON rule has `narration: ''`, and `Rules.merge` drops only nil, so it would blank the narration that the person typed.
- With Regla, a date code in the narration (see Rules) stays in the rule, and the row gets its own date (`ReviewRow#write`). Without Regla, the narration is saved as typed.
- Regla adds a `start_with` entry with only the fields that the row gives (`RulesText.with_rule`). The pattern starts as the description cut at the RFC, the `/REF` or the amount in dollars (`StatementReview.pattern`), because these change with each charge. The pattern must be the start of the description, it must be new, and the rule needs a field.
- A row that cannot be saved (an account that the ledger does not open, a closed account, a bad pattern) refuses the whole save with 422. The page shows the message on each such row and keeps every value. The account list is `LedgerAccounts.active`, the same as the editors use. A row with a missing account also gets "Abrir la cuenta y guardar" (see "A missing account").
- The form sends the SHA-256 of the file that it showed. If a job, a pull or another tab changed the file, the answer is 409, and the page shows the current rows as a fresh page does (empty, or with their guesses), because the lines moved.
- The rules file is written only after the statement passes the check, so a refused save leaves both files as they were. A failed push keeps the commit and says so in the notice.
- The account field is an `<input>` with a native `<datalist>`. The editors need a script because a textarea cannot use one. The payee field has a `<datalist>` of the ledger's payees, the same list as the edit dialog.
- Enter in a field does nothing: the first submit button of the form is hidden and disabled. ⌘↩ (Ctrl+↩ off a Mac) saves through Guardar (`reports.js`). Guardar stays at the bottom of the window. Under 40rem the bar drops the ⌘↩ hint, because a phone has no ⌘↩.
- On a touch screen, the fields, Regla and the guesses are 44 px tall, and Cuenta is 16 px. Under 16 px, iOS Safari zooms the page when a field gets the focus.
- A row can have a tax document: a received invoice of its amount, within 3 days (`CfdiMatch`, see `cfdi.md`). For an invoice that is paid later, the document is its payment receipt, within 10 days of the day of the payment. The row then shows a "Factura" box, ticked, with the issuer, which links to the document, and what the document says was bought. Narración starts with the first concept, cut at 80 characters, when the row has none. A save with the box ticked writes `cfdi: "<uuid>"` under the header of the transaction, also when the row gets no account, and the notice counts the rows "con su factura". The document is then offered to no other row.
- "Dividir" on a row adds a part, an account and an amount, under its fields (see Splits). Cuenta keeps the rest, and a note under the parts shows that rest while the person types. A part with an empty Cuenta is saved too: the rest stays unclassified, and the row comes back with what each account has.
- An account that takes only another currency shows "Monto en USD" after Cuenta (see "An account in another currency"). Such a row has no Regla, like a divided one.
- After a save, the page goes back to Revisar with the rows left, or to the movements when no row is left.

### Guesses (`lib/suggestions.rb`, `app/suggest.rb`, `prompts/suggest/`)

Revisar starts each Cuenta with the model's first guess, and shows the other two as buttons under the fields ("Otras"). When the field does not hold the first guess, as after a refused save where the person cleared it, all three show ("Sugeridas"). A click puts one in Cuenta (`reports.js`). A guess is only a value in the field: Guardar saves what the fields show.

- Each row goes to the model with the five closest past rows of the ledger, by shared words weighed by how rare they are (TF-IDF), and the account that the person chose for each. The words leave out the `/REF`, the amount in dollars and any word with a digit, and keep the RFC as one word. The past rows are every classified row of `accounts/*/*.beancount` whose account the model can answer.
- The answer is an enum of the open Expenses, Income and Equity accounts, filled at request time like the classifier's. A transfer to a bank is no guess and no example.
- A rule that matches a row but gives no account (AMAZON, PETCO) opts the row out: it gets no guess, because the person checks it elsewhere. A row with a tax document is not opted out: its line of the prompt ends with "— factura:" and what the document says was bought, and the instructions tell the model to judge by that. How often that guess is right has not been measured.
- Eight rows per call (`ROWS_PER_CALL`). Measured on 203 rows of the 2026 statements that the rules missed, each statement with only what came before it, with gpt-5.4-mini: one row per call, 66 % first guess right and 80 % in the three; eight rows, 64 % and 78 %; a whole statement in one call, 63 % and 74 %. Eight rows cost about 0.01 USD for a 36-row statement.
- The guesses come after each good job, outside the lock, and the job log says how many. A failure there is one line of the log, never a failed job, because the statement is already pushed. At the cap there is no call.
- For a statement processed before the guesses, or whose guesses failed, Revisar offers "Sugerir cuentas". It queues a corrida ("Sugerencias <Key> YYMM"), never a call in the request, because the call can take longer than the 30 s that kamal-proxy waits. The job page then leads back to Revisar. The button shows while there is a model key, no guesses file, no such corrida in the queue, and room under the cap. It also shows when a row with a tax document has no guess: the invoices come from the person's laptop, often after the statement and its guesses.
- The guesses are in `ledgers/<id>/suggestions/<Key> YYMM.json`, outside the ledger, keyed by date and description (`Suggestions.key`), so a save that moves the lines keeps the guesses of the rows left.
