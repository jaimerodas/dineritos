---
paths:
  - "lib/detailer.rb"
  - "lib/detailer/**/*"
  - "lib/beancount_detailer.rb"
  - "lib/rules_text.rb"
  - "app/editors.rb"
  - "docs/rules.md"
  - "lib/card_payments.rb"
  - "app/card_payments.rb"
  - "test/detailer_test.rb"
  - "test/detailer/**/*"
  - "test/beancount_detailer_test.rb"
  - "test/app/editors_test.rb"
---

# The rules of an account, and the transfers

## Rules (`lib/detailer/`, `lib/beancount_detailer.rb`, `app/editors.rb`)

`Detailer::Rules` is the pure matcher. The format of a rules file is in `docs/rules.md`. It collapses the whitespace of the description before it matches, so a rule matches the same text in the JSON and in the `.beancount` file.

- `Detailer` applies the rules to the JSON at job time. It must keep the other keys, because `StatementBalance` reads `closing_balance` after it.
- `BeancountDetailer` applies them again to a `.beancount` file. It changes only transactions that still post to `Expenses:FIXME`, and skips the `!` flag. So it is idempotent, and hand edits are safe.
- A narration can hold date codes (`Renta %B %Y`), only the ones in `Rules::DATE_CODE` and not all of `strftime`, because "IVA 16%" must stay. The date is the day of the payment. A payee takes no codes.
- `Rules.merge` skips an empty field, so a blank payee keeps the payee of the transaction. It does not skip `''` written in the YAML.

The rules editor:

- Saves with LF line endings, because a browser sends a textarea with CRLF.
- Validates with `YAML.safe_load` and a probe call to `matches_for`.
- Adds an entry as text (`RulesText.with_rule`), not with `YAML.dump`, so the comments, the quotes and the order stay.
- `back_path` accepts only `/accounts/<Key>/<YYMM>`.

## Transfers

A transfer between two accounts with statements is on both statements, and the rules of both sides point at `Assets:Transfers`. The account is zero when both statements are in the ledger, so the balance is the check. rledger runs no Python plugin, so nothing matches the two sides. Each statement keeps all its rows, so it matches its PDF.

- A payment to an account with no statements (a loan) points at that account. Both sides must be in one currency.
- In Revisar, a card payment is a sentence and not an account ("Pago de <Key>", `CardPayments`). The server turns it into `Assets:Transfers`, or into `Equity:Tarjetas-sin-subir` (`AWAY`) when no statement of the card covers the payment, so it is neither spending nor net worth. The second half goes to the account where the first one waits, so the two add up to zero and no older file changes. `AWAY` never goes into a rule, and it is not offered as an account. A payment that a rule classifies does not pass here.
- Inside a `Multi` statement, a rule points at the other account, and `Multi#convert` drops the mirror row.
- In the user's ledger, a transfer before the November 2026 statements has one side deleted by hand. That is not an error.
