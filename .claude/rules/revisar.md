---
paths:
  - "app/statements.rb"
  - "app/review.rb"
  - "app/review_form.rb"
  - "app/suggest.rb"
  - "app/rows.rb"
  - "lib/statement_rows.rb"
  - "lib/statement_review.rb"
  - "lib/review_row.rb"
  - "lib/category_names.rb"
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

A statement has three views, each at its own URL under `/accounts/<Key>/<YYMM>`: Ver, Revisar (`/review`) and Editar (`/beancount/edit`). The route constraints in `app/statements.rb` keep `config` and `rules` out of the period segment.

## Statement page (`app/statements.rb`)

- The page reads the `.beancount` file, not the JSON, because rules and edits change only the file. `StatementRows` takes the amount from the source posting. The other postings are the classification, and `Expenses:FIXME` means unclassified.
- Revisar takes a row with exactly one `Expenses:FIXME`. A row with several is a hand edit.
- Ver shows each movement with the partial of the journal (`_txn.erb`, `app/rows.rb`), with `fold: false`. The account of the page is on no row, except on a Multi. An amount shows under the headline only when it differs from it, as in a split.
- The bank's description shows apart, folded, only when the transaction has `source_desc`.
- Revisar has its own row, with the bank's description as the headline.
- `beancount_html` colors the text with one regex over the escaped text. A line that matches nothing stays plain.
- The pipelines without rules have no Revisar: Ver shows the summary and the text, read only.

## Revisar (`app/review.rb`, `lib/statement_review.rb`)

Revisar is one form with every unclassified row, and one save is one check, one commit and one push.

- The save applies the rows, adds the new rules, and runs the account's rules on the rows that the person did not fill. The rules never run on a filled row: a rule can hold `narration: ''`, which would blank what the person typed.
- An empty field changes nothing.
- One row that cannot be saved refuses the whole save with 422, with the message on each such row and every value kept.
- The form sends the SHA-256 of the file. When the file changed, the answer is 409 with the current rows, because the lines moved.
- The rules file is written only after the statement passes the check.
- "Siempre" adds a `start_with` entry (`RulesText.with_rule`). The pattern stops before what changes with each charge (`StatementReview.pattern`), and it must be new and the start of the description. A date code in the narration stays in the rule, and the row gets its own date.
- A divided row, or one in another currency, has no "Siempre" (see `editors.md`).
- A row can have a "Factura" box, ticked, for the tax document that `CfdiMatch` proposes (see `cfdi.md`).
- Cuenta takes the name of a category without its root, its accents or its last words (`CategoryNames`), and the full name is what every page shows. A word that several names have, or a bank, is refused with the names. A word that none has is a new category: an expense or an income by the sign of the row. A refused save comes back with the full names, because the field of another currency needs them.
- Enter in a field does nothing, because the first submit button is hidden and disabled. ⌘↩ saves.
- On a touch screen, a field has text of 16 px or more. Under that, iOS Safari zooms the page.
- The account field is an `<input>` with a native `<datalist>`. The editors need a script, because a textarea cannot use one.

### Guesses (`lib/suggestions.rb`, `app/suggest.rb`, `prompts/suggest/`)

Each Cuenta starts with the model's first guess, and the other two are buttons. A guess is only a value in the field.

- Each row goes to the model with the five closest classified rows of the ledger, eight rows per call (`ROWS_PER_CALL`, a balance of cost and accuracy).
- The answer is an enum of `Categories.all` and the sentences of `CardPayments` (see Transfers). Another transfer is no guess and no example.
- A rule that matches a row and gives no account opts the row out, unless the row has a tax document.
- The guesses run after each good job, outside the lock. A failure is a line of the job log, never a failed job.
- "Sugerir cuentas" queues a corrida, never a call in the request: kamal-proxy waits only 30 s.
- They are in `ledgers/<id>/suggestions/`, keyed by date and description (`Suggestions.key`), so a save that moves the lines keeps the rest.
