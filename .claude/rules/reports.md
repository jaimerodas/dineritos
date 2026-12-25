---
paths:
  - "app/reports.rb"
  - "app/charts.rb"
  - "app/errors.rb"
  - "app/sorting.rb"
  - "app/rows.rb"
  - "lib/reports.rb"
  - "lib/period.rb"
  - "lib/ledger_files.rb"
  - "public/charts.js"
  - "app/views/report_*.erb"
  - "app/views/_report_*.erb"
  - "app/views/journal.erb"
  - "app/views/_txn.erb"
  - "app/views/errors.erb"
  - "app/views/_empty_ledger.erb"
  - "test/app/reports_test.rb"
  - "test/app/errors_test.rb"
  - "test/reports_test.rb"
  - "test/period_test.rb"
  - "test/ledger_files_test.rb"
---

# Reports (`app/reports.rb`, `lib/reports.rb`, `lib/period.rb`)

`Reports` runs `rledger query --no-cache -q -f json` on the main file, so the options, opens, balances and prices are all in. It accepts both row shapes: rledger 0.22 prints objects and 0.24 prints arrays (`Reports.table`). It also accepts both shapes of an inventory's entry: bare in 0.24, and `{cost, units}` in 0.25, which production has (`Reports.amount`). One query takes 0.01 s and 18 MB on the real ledger, so there is no cache. rustledger warns when an account closes with a balance that is not zero, and `-q` keeps that warning off stderr.

Each ledger is the data of its owner, so rledger runs only after `LedgerFiles.all` (`lib/ledger_files.rb`) passes the ledger:

- It walks the main file and every include, at any depth, globs included, as real paths.
- It raises `LedgerFiles::Unsafe` when an `include`, a `document`, or `option "documents"` resolves outside the real path of the ledger. It also raises when a `plugin` is not the whole name of a built-in plugin of rledger 0.25, or is `document_discovery`, which lists the directories in its config. rledger 0.25 reads any other name with a dot (`x.zerosum`) as a Python file: it downloads a Python runtime and runs the file. 0.24 looked at the last segment only.
- The regexes match more than rledger follows. Its parser skips what it does not know, so `include ! "../../other/repo/main.beancount"` read another ledger on 0.24, and an `include` after a CR did on 0.25 (found and closed in December 2026). So any text may stand between the words, and a string may hold a newline. Before a new version of rledger, run random lines with a target outside the ledger through the new binary: each one that it follows must raise `Unsafe`.
- A glob include with `[ ] { }`, or any path with `\`, is refused. Ruby's `Dir.glob` reads those characters in another way than rledger's glob, so the walk could check other files than rledger reads.
- `Reports.run` turns `Unsafe` into a `Reports::Error`. `Reports.check` returns it as one `UNSAFE` error at the line to fix, so the menu and the editors show it, and an edit can repair the ledger.
- It refuses a ledger with more than 4 MB of text (`LedgerFiles::MAX_BYTES`), and counts each file before it reads it. rledger 0.25 needs about 11 MB of memory for each MB of text, plus 10 MB (measured on 0.75 and 4 MB ledgers; 0.24 needed twice that). The user's ledger is 0.74 MB.
- On the real ledger (150 files), a walk takes 8 to 9 ms. There is no cache, because the stamp of `ledger_errors` sees only `.beancount` files.
- `Reports.safe_capture` holds the ledger's lock from the walk through the rledger run, so no pull or write lands in between.
- `Reports.run` puts `--` before the file and the query. Without it, a query that starts with `-` is an option of rledger: `-o<path>` writes a file and `-F<path>` reads one (measured on 0.24 and 0.25).
- rledger runs with `PATH`, `HOME` and `TZ` only, so no secret reaches it. It reads `.rledger.toml` from its working directory. That is the app's directory, so never start rledger inside a ledger.

- `income(from, to)` sums the Income and Expenses postings in the period.
- `balance(at)` values every account on that day. It adds three made-up equity rows, so that Assets − Liabilities = Equity on the page. `Reports::SYNTHETIC` lists them, and they have no journal link.
- The three rows are `Equity:Utilidades-acumuladas` (Income plus Expenses to that day), `Equity:Ganancias-no-realizadas` (cost against market value of the assets) and `Equity:Conversiones` (the rest: old postings in other currencies at the closing rate).
- MXN mode is the default. Both reports convert with `CONVERT(…, 'MXN', date)` at the closing date of the period. A commodity with no price stays in its own column. `?mxn=0` (the "Por moneda" tab) shows each currency as it is.
- `?period=` is `all`, `2026`, `2026-T3` or `2026-09` (`Period`). Any other value means the current year. The balance sheet is a snapshot at the last day of the period, or today while the period runs.
- `?sort=` orders the accounts under each parent by name or by one currency column (`App::REPORT_SORT`).
- On a ledger with no entries, `Reports.first_date` is nil. The pages then show one sentence with the next step, over tables at zero.
- "Actualizar" posts to `/ledger/pull`, pulls, and returns to the view it was on, Resumen or Tabla (`App#pulled`). In "Varios cambios" it first commits the held saves, locally (`App.pull`, see `pending.md`).

`report_query` builds every toolbar link. The menu builds its own (`menu_path`): a report opens its Resumen, except from a Tabla, which leads to the Tabla of the other report. From one report to another it keeps the period, and between the tables also the currency and the sort. A Resumen is in MXN, so a link to it drops the currency. It keeps `mxn`, `chart` and `sort` on the page where they apply. It keeps the journal filter (`account`, `q`) only between journal pages, so a filter never gets into a report.

## Journal (`/journal`)

The journal lists the postings behind a report figure, and every amount on the two reports links to it. Its queries use the same date bounds and the same `CONVERT` as `income`, so the matched postings add up to the figure. A figure on the balance sheet is cumulative, so the journal shows its movements, not the figure.

- `?account=` is a prefix: a parent means its subtree, and empty means every account. It must match `[A-Za-z0-9:-]*`, or the answer is 404. This is the trust boundary in front of the query.
- The amount of a row is the sum of its matched postings in the sign of the person's money (`Reports.money_sign`): positive when the net worth goes up. Assets and Liabilities read as the ledger has them. Expenses, Income and Equity are flipped. So a charge is negative on its card and on its expense account, and income is positive. The total, the Saldo column and the amount sort use the same sign. Negative is orange and positive is green.
- The total of an Expenses or a Liabilities journal is thus the figure of the report with the other sign. The reports keep the report sign (`Reports.sign`).
- The postings inside a row and the balance rows keep the sign of the ledger, and have no color. They are the numbers of the file, and the edit dialog shows the same ones.
- A row is `_txn.erb`, the same partial as on a statement (see `revisar.md`), with the helpers of `app/rows.rb`. Its postings start with the matched ones, muted: the account of the page, then where the money went.
- `Reports.journal` also asks for `ENTRY_META('source_desc')`, the bank's description that a rule or an edit keeps when it replaces the narration. The row shows it under the postings. A transaction without it shows no such line, because its narration is that description.
- It also asks for `ENTRY_META('cfdi')`, the line that names the tax documents of the transaction. The row shows them under the postings (see `cfdi.md`).
- In a row of a statement file, a narration that is still the bank's shows its RFC and /REF part small and muted (`split_description`). A row of another file shows its narration as it is, because a hand entry can have "; " in it.
- `?q=` filters on payee or narration. `Reports.bql_text` escapes it and turns `'` into `.`, because a BQL string cannot escape a quote. `Reports.own_postings`, the query of the candidates of a tax document (`cfdi.md`), takes the words of `?buscar=` through the same function.
- `Reports.journal_index` gives one light entry for each transaction. The count, the total, the sort and the charts read it. The page then fetches only its 200 transactions, whole, by `id` (`Reports.journal`).
- The reason is memory. The full journal of every account left Puma at 124 MB, near the cap of 128 MiB at the time. With the index and pages of 200, the same requests end at 67 MB.
- rledger numbers `id` in ledger order, so `[date, id]` keeps the entries of one day in file order.
- With an account, a date sort and no `q`, the page also shows the balance assertions of the period (`Reports.balances`). One query has the account and the amount, the other has the location, and the code zips them. Balances stay out of the index, so the count, the total and the charts do not change.
- On an Assets, Liabilities or Equity account, with a date sort and no `q`, each transaction also shows the balance after it, in the sign of the rows (`journal_running`), so the Saldo of a card is negative. The balance starts from `Reports.opening`, the same query as the Saldo chart, and runs over the whole index, so page 2 starts where page 1 ends. Newest first is date-asc reversed, also inside one day, so a row shows the same balance in both orders.
- A row inside the directive of a ledger error gets the red band and the error message.

## Charts (`app/charts.rb`, `public/charts.js`)

Ground rules:

- A chart exists only on its own view: a Resumen, or `?chart=<name>`. A page without it has no chart block, no data and no script.
- Ruby embeds the rows as JSON in `script#chart-data`, and `charts.js` aggregates and draws them with d3. A new chart on the same rows needs JavaScript only.
- A chart that needs other data gets its own query in `Reports`. That query runs only when the chart is on.
- d3 7.9.0 and d3-sankey 0.12.3 are vendored UMD files in `public/`, loaded with deferred script tags. There is no node, no bundler and no CDN. To upgrade, replace the file.
- Every color and font comes from `style.css`, never from attributes set in JavaScript. So dark mode and the palette hold. The one exception is the `--tone` of a band of Patrimonio, which d3 chooses, the same in both schemes.
- There is no JavaScript test runner, on purpose. Rack tests cover the menu and the JSON, and a person compares the drawing with the page total.

The journal of one account has four charts (`App::CHARTS`): Histograma, Saldo, Subcuentas and Contrapartes. `chart_options` offers Saldo for Assets, Liabilities and Equity, Histograma for the others, and a treemap only with two groups or more. Saldo is off while `q` is set, because the opening balance of a filtered subset means nothing. Saldo has its own query: `Reports.opening` sums the account before the period. Its last point in MXN mode equals the figure on the balance sheet for that period, with the other sign for Liabilities.

The balance line is the Saldo column as a drawing, so it has the sign of the rows. The other charts have the report sign (`chart_data`): a spend draws upward, and a treemap shows only the positive sums.

In MXN mode, a histogram bar and the journal page that it links to can differ by a few pesos. `CONVERT` prices each period at its own closing date.

Each report has two views beside its title, Resumen and Tabla (`App::SUMMARIES`, the user asked, December 2026). The Resumen of Balance general is Patrimonio (`patrimonio.md`), and the one of Estado de resultados is the Sankey, in MXN only, which replaces the tables, so there the choice of currency does not show. On a phone the income statement has no views and shows its tables with the choice of currency, because the Sankey does not fit. `charts.js` measures the chart block on `load`, because a deferred script can run before the stylesheet lays out the page. It draws the whole chart again each time that width changes, with the window or in each frame of the menu's slide (`follow`), and `chosen` keeps what the person chose: the buckets, the picked month, its window and the box of Bienes. A new choice on a chart goes in `chosen`, or a redraw loses it. The height of the svg is fixed, so nothing under it moves while the width changes. There is no JavaScript test in the repo: check a change in a browser.

- The income statement (`?chart=sankey`) shows a Sankey of the MXN flows, from the income accounts to the expense accounts, plus the net result, so it always balances. A leaf with a negative net (a refund larger than the spend) moves to the other side. A subtree under 1 % of its side folds into "Otras". On phones, the tables show instead.
- The balance sheet had a zoomable icicle of the Assets until December 2026. The user took it out: Patrimonio shows the same accounts, and the debts, on each month.

## Errors (`app/errors.rb`)

`Reports.check` runs `rledger check -f json` and keeps each error once, with its code, message, file, first line and end line. `App.ledger_errors` caches the result by the mtime of every `.beancount` file. On the real ledger, the scan takes 3 ms, and the check takes 46 ms and a 20 MB child process. The count of Errores in the menu, the journal, the editors and `/errors` all read it.

A failed balance (`E2001`) shows in Spanish with the gap. It links to the journal of its account for the year of the day before the balance. A balance counts what came before its date, and that year also holds the last good balance.
