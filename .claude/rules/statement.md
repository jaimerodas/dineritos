---
paths:
  - "lib/statement.rb"
  - "lib/statement_balance.rb"
  - "lib/opening_balance.rb"
  - "lib/dollar_rates.rb"
  - "lib/pipeline.rb"
  - "lib/beancount_merger.rb"
  - "lib/converters/base.rb"
  - "lib/converters/default.rb"
  - "lib/converters/amounts.rb"
  - "lib/converters/account_targets.rb"
  - "lib/converters/fintual.rb"
  - "prompts/default/**/*"
  - "prompts/bbva/**/*"
  - "prompts/multi/**/*"
  - "prompts/fintual/**/*"
  - "test/statement_test.rb"
  - "test/statement_balance_test.rb"
  - "test/opening_balance_test.rb"
  - "test/dollar_rates_test.rb"
  - "test/pipeline_test.rb"
  - "test/beancount_merger_test.rb"
  - "test/converters/default_test.rb"
  - "test/converters/amounts_test.rb"
  - "test/converters/fintual_test.rb"
---

# From a PDF to a `.beancount` file

## Statement (`lib/statement.rb`)

The steps, in order:

1. Find the account in `accounts.yaml`. A pull can remove it after the confirm.
2. Refuse if the outputs exist and `overwrite` is false.
3. Put the PDF in the bucket.
4. Extract. The PDF goes inline, in base64, in one request.
5. Run `pipeline.validate!`.
6. Delete the local PDF.
7. Save the cutoff day and the JSON, apply the rules, convert, and add the `include` line.

The order protects the PDF: the bucket has it before the paid step, and the local copy survives each failure before step 6. Steps 3 to 6 take minutes and hold no lock. Step 7 and the caller's block (the dollar rates and the commit) run in one `Ledger.lock`.

`LLM.report` gives each `LLM::Error` class a policy: a recoverable error gives the result `ERROR`, and a bad key or no credit raises again. Each result other than `OK` keeps its reason in Spanish (`Statement#failure`). A plain `raise` in a job body is a message for the person. Any other error class is a bug, and the job keeps its name.

## Pipelines (`lib/pipeline.rb`)

`Pipeline.for(account_config)` selects a strategy from `converter_type`: `Default`, `Multi`, `CetesDirecto`, `Fintual` or `Alpaca` (`plata` is an alias of `alpaca`). A new statement type is one strategy and one converter.

Only `Default` and `Multi` have rules. For the others, `/accounts/<Key>/rules` is a 404.

`Multi` is a `Default` for one PDF with several accounts of one bank. The `accounts` map in `accounts.yaml` connects each printed name to a Beancount account, and the model sees only the printed names. A transfer between two of those accounts is in both sections: when a rule points a row at another account of the statement, `Multi#convert` drops the mirror row (same date, opposite amount).

### Balances (`lib/statement_balance.rb`)

`Default` and `Multi` end with a `balance` line from the closing balance that the PDF prints (`closing_balance`, or `closing_balances` for Multi). A missing balance means no line. A failed line never fails the job: Cuentas shows "saldo no cuadra". CetesDirecto and Alpaca write their own balances, and Fintual writes none.

The line goes on the closing day, which Beancount checks before the rows of that day. It is an expression: the PDF's number, minus this statement's rows of that day or later, plus the next statement's rows dated before the close. Do not move it to the day after the close, because the next statement often holds a charge dated on the closing day. When the next statement has such rows, `write` writes the block under `StatementBalance::MARK` of the previous file again, and a hand edit to it is lost. Without a `cutoff_day` there is no line, so step 7 saves the cutoff day first.

### The opening balance (`lib/opening_balance.rb`)

The first statement of a `Default` or `Multi` account writes a "Saldo inicial" next to the `open`: the opening balance that the PDF prints, or the closing one minus the rows when it prints none. With the printed one, a row that the model missed fails the balance, and `StatementBalance.unexplained` tells it from a missing month. An older statement computes it again and moves it, and the `open`, back.

- The comment over it is the mark. Only an account with the mark, or one whose first statement this is and that nothing else posts to, gets one. An account from before keeps the opening that its owner wrote.
- It depends on the statements up to the first one that prints a balance, and never on a later one. So a missing month fails the next balance by what moved in it, and `Dashboard.gap` names the month. Do not let the opening absorb that.
- It is a transaction and not a `pad`, because a `pad` would also take the difference of a row that someone deletes, and it is an error when the difference is zero.

## Dollar rates (`lib/dollar_rates.rb`)

`DollarRates.update` runs in the block of each job, before the commit. It writes a `price USD` line for each closed month after the last one in the ledger, from the FIX of Banco de México.

- Without it, rledger takes a rate from the last purchase of dollars.
- It never fills an older gap. A price of the day before the last one counts for its month.
- A failure is a line of the job log, never a failed job. All the months go in one write, or none.
- `prices.beancount` counts only when the ledger includes it. Else each job would write the same lines again.

## Converters (`lib/converters/`)

Every amount goes through `BigDecimal`, because a float residue breaks Beancount. `Amounts` writes thousands with commas, and `Beancount::Transaction` removes them when it reads an amount back.
