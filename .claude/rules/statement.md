---
paths:
  - "lib/statement.rb"
  - "lib/statement_balance.rb"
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
  - "test/dollar_rates_test.rb"
  - "test/pipeline_test.rb"
  - "test/beancount_merger_test.rb"
  - "test/converters/default_test.rb"
  - "test/converters/amounts_test.rb"
  - "test/converters/fintual_test.rb"
---

# From a PDF to a `.beancount` file

## Statement (`lib/statement.rb`)

`Statement` processes one PDF for an account and a period. The steps, in order:

1. Find the account in `accounts.yaml`. A pull can remove it after the confirm.
2. Refuse if the outputs exist and `overwrite` is false.
3. Put the PDF in the bucket.
4. Extract. The PDF goes inline, in base64, in one request.
5. Run `pipeline.validate!`.
6. Delete the local PDF.
7. Save the JSON, apply the rules (when the pipeline has rules and the account has a rules file), convert, and add the `include` line.

The order protects the PDF. The bucket has it before the paid step, and the local copy survives each failure before step 6. `LLM.report` gives each `LLM::Error` class a policy. A recoverable error (rate limit, network, API) gives the result `ERROR`. A bad key or no credit raises again.

Each result other than `OK` keeps its reason in Spanish (`Statement#failure`), and the job fails with it. So the Bandeja and the job page say what went wrong, such as "OpenAI llegó a su límite de uso: reintenta en un minuto.", and not only that the job failed. A plain `raise` in a job body is a message for the person, so `Jobs` keeps only its text. Any other error class is a bug, and the job keeps the class name.

Steps 3 to 6 take minutes and hold no lock. Step 7 and the caller's block (the cutoff day, the dollar rates and the commit) run in one `Ledger.lock`. An error there raises, and the job fails with its message.

## Pipelines (`lib/pipeline.rb`)

`Pipeline.for(account_config)` selects a strategy from `converter_type`: `Default`, `Multi`, `CetesDirecto`, `Fintual` or `Alpaca` (`plata` is the old name of `alpaca`). A strategy gives the summary line, owns `validate!`, can change the extraction request, and calls its converter. A new statement type is one strategy and one converter.

Only `Default` and `Multi` have rules. For the other pipelines there are no rule links, no rules editor and no "Aplicar reglas", and `/accounts/<Key>/rules` is a 404.

`Multi` is a `Default` for one PDF that covers several accounts at one bank, each in a section "Movimientos de <name>". The `accounts` map in `accounts.yaml` connects each printed name to a Beancount account. The `account` enum of the schema holds only the printed names, so the model never sees a Beancount name. A transfer between two of those accounts appears once in each section. When a rule points a row at another account of the same statement, `Multi#convert` drops the mirror row (same date, opposite amount).

### Balances (`lib/statement_balance.rb`, November 2026)

`Default#convert` and `Multi#convert` end with `StatementBalance.write`: a `balance` line from the closing balance that the PDF prints. The prompts ask for it as `closing_balance` (`closing_balances`, one per section, for Multi): "Saldo al corte" on AMEX, "Pago para no generar intereses" on the other cards, "Saldo Final" on BBVA. A missing balance means no line. A failed line never fails the job: Recientes shows "saldo no cuadra" (see Dashboard). CetesDirecto and Alpaca write their own balances. Fintual writes none.

Where the line goes comes from a measurement on 22 AMEX PDFs (20 month-to-month checks):

- The day after the close, with the printed balance: 5 of 20 pass. The next statement often holds a charge dated on the closing day.
- The closing day, which Beancount checks before that day's rows, minus the statement's own rows of that day or later: 17 of 20. The 3 failures are Amazon charges that AMEX bills a month late, dated a few days before the close.
- The same, plus the next statement's rows dated before the close: 20 of 20.

So the line is an expression, each term written out, with the PDF's number first: `2026-11-03 balance Liabilities:Amex  -1,004.20 + 4.20 MXN`. When the next statement has rows dated before the previous close, `write` cuts the block under `StatementBalance::MARK` from the previous file and writes it again. A hand edit to that line is lost then. Without a `cutoff_day` there is no line, so the first statement of an account has none.

## Dollar rates (`lib/dollar_rates.rb`, December 2026)

`DollarRates.update` runs in the block of each job, before the commit, so a rate needs no scheduler and no commit of its own. It writes a `price USD` line for each closed month after the last one in the ledger, from the FIX of Banco de México (series SF43718).

- rledger also takes a rate from a purchase of dollars (`500 USD @@ 9,872.64 MXN`). So before this, a report used the last rate typed by hand or the last purchase, whichever was newer, and October 2026 closed at the rate of September.
- It continues from the last price and never fills an older gap. A price of the day before the last one counts for its month, because the user's ledger has them on the 30th.
- A failure is a line of the job log, never a failed job: the statement is worth more than the rate, and the next job asks again. All the months go in one write, or none.
- The call holds the ledger's lock, as the pull and the push do. The read timeout is 15 s.
- `prices.beancount` counts only when the ledger includes it. In a file that rledger does not read, each job would write the same lines again.

## Converters (`lib/converters/`)

Every amount goes through `BigDecimal`, because a float residue such as `-5.55e-17` breaks Beancount. `Amounts` writes thousands with commas (`-15,596.89 MXN`). Beancount accepts them, and `Beancount::Transaction` removes them when it reads an amount back. `BeancountMerger` adds an `include` line, relative to the directory of the main file.
