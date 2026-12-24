---
paths:
  - "lib/detailer.rb"
  - "lib/detailer/**/*"
  - "lib/beancount_detailer.rb"
  - "lib/rules_text.rb"
  - "app/editors.rb"
  - "docs/rules.md"
  - "test/detailer_test.rb"
  - "test/detailer/**/*"
  - "test/beancount_detailer_test.rb"
  - "test/app/editors_test.rb"
---

# The rules of an account, and the transfers

## Rules (`lib/detailer/`, `lib/beancount_detailer.rb`, `app/editors.rb`)

`Detailer::Rules` is the pure matcher. The format of a rules file is in `docs/rules.md`. Before it matches, it collapses the whitespace of the description, as the converter does when it writes the narration. So a rule matches the same text in the JSON, where the model can keep line breaks, and in the `.beancount` file.

`Detailer` applies the rules to the JSON at job time. It keeps the other keys of the JSON, because `StatementBalance` reads `closing_balance` after it. `BeancountDetailer` applies them again to a `.beancount` file. It changes only transactions that still post to `Expenses:FIXME`, and it ignores transactions with the `!` flag. So it is idempotent, and hand edits are safe. `POST /accounts/<Key>/<YYMM>/detail` runs it and commits only when something changed.

A narration can hold the date of its transaction (December 2026): `narration: Renta %B %Y` gives "Renta Enero 2026".

- `Rules.merge` takes the date, and only its two writers give one: `Detailer` from the JSON, and `BeancountDetailer` from the block.
- The codes are `%d`, `%m`, `%y`, `%Y`, `%b` and `%B` (`Rules::DATE_CODE`), not all of `strftime`: Ruby gives the month names in English, and "IVA 16%" must stay. The names come from `Period::MONTHS`.
- Only the narration: a payee is a name.
- The date is the day of the payment, not the month that it pays. On the user's ledger, the rent is always on day 1 or 2, but a mesada paid on April 30 was for May. A person corrects such a narration by hand.
- The date is read only when the narration has a code. So a date that cannot be read fails only such a rule.

The rules editor:

- Saves with LF line endings. A browser sends a textarea with CRLF, and an early version saved the file that way.
- Validates with `YAML.safe_load` and a probe call to `matches_for`.
- Adds the "Hacer regla" entry as text (`RulesText.with_rule`, which Revisar also uses), not with `YAML.dump`, so the comments, the quotes and the order stay.
- Leaves the new fields empty. `Rules.merge` skips an empty field, so a blank payee keeps the payee of the transaction.
- Returns to Revisar of the statement after a save through `back`, where "Aplicar reglas" runs the new rule. `back_path` accepts only `/accounts/<Key>/<YYMM>`.

### Transfers (issue #15, November 2026)

A transfer between two accounts with statements, such as a BBVA payment to Amex, is on both statements. The rules of both sides point at `Assets:Transfers`, so the account is zero when both statements are in the ledger. The rest is a transfer with a side missing, which the first page shows (see Dashboard). Each statement keeps all its rows, so it matches its PDF, and Sobrescribir brings back nothing that a person deleted.

Before, each side pointed at the other account, and the person deleted one copy by hand. A count on the real ledger found 117 such transfers, 107 with a side deleted, about 6 a month. A delete left no trace, made the statement differ from its PDF, and came back with Sobrescribir.

- This is the clearing account of plain-text accounting: the hledger FAQ gives it as one of three ways (with a rule that skips one side, and a delete by hand), and the zerosum plugin of Beancount uses `Assets:Zerosum:Transfers`. rledger runs no Python plugin, so there is no matching: the balance is the check.
- A payment to an account with no statements (a loan) still points at that account. Both sides must be in one currency.
- Inside a `Multi` statement, a rule that points at another account of the same statement stays as it is: `Multi#convert` drops the mirror row.
- The user's ledger uses it from the November 2026 statements on. The older transfers keep the delete.
