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

`Reports` runs `rledger query` on the main file and reads its JSON. Production has rledger 0.25. `Reports.table` and `Reports.amount` also accept the shapes of older versions.

## Safety (`lib/ledger_files.rb`)

Each ledger is the data of its owner, so rledger runs only through `Reports.safe_capture`, after `LedgerFiles.all` passes the ledger:

- It raises `Unsafe` when an include, a document or the `documents` option leaves the real path of the ledger, or when a plugin is not a built-in one of rledger 0.25. rledger runs any other plugin name with a dot as a Python file.
- Its regexes match more than rledger follows, on purpose, because rledger's parser skips what it does not know. Before a new version of rledger, run random lines with a target outside the ledger through the new binary: each one that it follows must raise `Unsafe`.
- It refuses a glob with `[ ] { }` and a path with `\`, which Ruby and rledger read in different ways.
- It refuses more than 4 MB of text (`MAX_BYTES`), because rledger needs about 11 MB of memory for each MB.
- `Reports.check` gives an unsafe ledger as one `UNSAFE` error at the line to fix, so an edit can repair it.
- `safe_capture` holds the ledger's lock from the walk through the run.
- `Reports.run` puts `--` before the file and the query. Without it, a query that starts with `-` is an option that reads or writes a file.
- rledger gets `PATH`, `HOME` and `TZ` only. It reads `.rledger.toml` from its working directory, so never start it inside a ledger.

## The two reports

- `balance(at)` adds three made-up equity rows (`Reports::SYNTHETIC`), so that Assets − Liabilities = Equity. They have no journal link.
- MXN is the default, at the closing date of the period. `?mxn=0` shows each currency as it is. A commodity with no price keeps its own column.
- `?period=` is `all`, `2026`, `2026-T3` or `2026-09`. Any other value is the current year.
- `Reports.first_date` is nil on a ledger with no entries, and the pages must still open.
- Each report has two views, Resumen and Tabla (`App::SUMMARIES`). The Resumen of Balance general is Patrimonio (`patrimonio.md`). The one of Estado de resultados is the Sankey (`?chart=sankey`), in MXN only. On a phone, the income statement shows only its tables.
- `report_query` builds the toolbar links, and `menu_path` the ones of the menu. The journal filter (`account`, `q`) stays between journal pages, and never gets into a report.

## Journal (`/journal`)

The journal lists the postings behind a figure, with the same bounds and the same `CONVERT` as `income`, so they add up to it. On the balance sheet a figure is cumulative, so there the journal shows its movements.

- `?account=` is a prefix that means a subtree. It must match `[A-Za-z0-9:-]*`, else 404. This is the trust boundary in front of the query. `Reports.bql_text` escapes `?q=`, and every other free text.
- There are three signs. A journal row, its total and the Saldo column use `Reports.money_sign`: positive when the net worth goes up, so a charge is negative. The reports use `Reports.sign`. The postings inside a row keep the sign of the file.
- `Reports.journal_index` gives one light entry for each transaction, for the count, the total, the sort and the charts. Only the 200 of the page are fetched whole (`Reports.journal`). Keep it so: the full journal takes about twice the memory of Puma.
- `[date, id]` keeps the entries of one day in the order of the file.
- The balance rows and the Saldo column show only on one account, with a date sort and no `q`.
- A row is `_txn.erb`, the same partial as on a statement (see `revisar.md`).

## Charts (`app/charts.rb`, `public/charts.js`)

- A chart exists only on its own view. A page without one has no chart block, no data and no script.
- Ruby embeds the rows as JSON in `script#chart-data`, and `charts.js` aggregates and draws them. A new chart on the same rows needs JavaScript only. One that needs other data gets its own query, which runs only when the chart is on.
- d3 and d3-sankey are vendored UMD files in `public/`. There is no node, no bundler and no CDN.
- Colors and fonts come from `style.css`, never from attributes set in JavaScript. The one exception is the `--tone` of a band of Patrimonio.
- The chart is drawn again on each change of width. What the person chose must be in `chosen`, or a redraw loses it.
- `charts.js` measures the block on `load`, because a deferred script can run before the stylesheet lays out the page.
- Saldo is off while `q` is set. It has the sign of the rows, and the other charts have the report sign (`chart_data`).
- In MXN, a histogram bar and its journal page can differ by a few pesos, because each period converts at its own closing date.
- There is no JavaScript test. Check a change in a browser, against the total of the page.

## Errors (`app/errors.rb`)

`App.ledger_errors` caches `Reports.check` by the mtime of every `.beancount` file. The menu, the journal, the editors and `/errors` read it. A failed balance (`E2001`) links to the journal of its account for the year of the day before the balance.
