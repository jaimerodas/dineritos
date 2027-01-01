---
paths:
  - "app/dashboard.rb"
  - "app/home.rb"
  - "app/home_figures.rb"
  - "app/trend.rb"
  - "app/accounts.rb"
  - "app/categories.rb"
  - "lib/categories.rb"
  - "lib/account_config.rb"
  - "lib/account_block.rb"
  - "lib/new_account.rb"
  - "app/views/dashboard.erb"
  - "app/views/account*.erb"
  - "app/views/categories.erb"
  - "app/views/_account.erb"
  - "app/views/_closing.erb"
  - "test/app/dashboard_test.rb"
  - "test/app/accounts_test.rb"
  - "test/app/categories_test.rb"
  - "test/categories_test.rb"
  - "test/account_config_test.rb"
  - "test/account_block_test.rb"
  - "test/new_account_test.rb"
---

# The Dashboard and Cuentas

## The first page (`app/home.rb`)

First what waits, then the net worth and the year in words, and one line with the net worth of the last 12 months, beside the words on a wide screen. The words fill the width of their column.

- Each line is one sentence, what waits and since when, and one link to where it is solved (`home_lines`, in the order of `HOME_ORDER`). The row has no button and no word for the action: the line says what is wrong, and the › says that it is a link. Its words for an upload and a corrida are its own (`HOME_UPLOADS`, `HOME_JOBS`), because Subidas and Cuentas have short statuses. "Transferencias sin pareja" shows while `Assets:Transfers` (`CardPayments::TRANSFERS`) is not zero today. A payment in `CardPayments::AWAY` asks for the statement of the card for 60 days, and the words of the year say it apart from the spending and the capital.
- A missing or failed statement whose upload waits shows only as the upload.
- The errors of the ledger are one line, without the failed balances of the statements of the table.
- `HomeFigures` has the numbers: the total of Patrimonio today and at the end of last year, and Estado de resultados of the year. Each number must match the page that it links to, except what was spent, which leaves out `Expenses:FIXME`: that has its own sentence, because a salary that waits for Revisar would take away from the spending. What is left of the year counts both. A line names each currency with no price in pesos.
- What the net worth grew is not what was earned minus what was spent: prices and the dollar move it too, and so does what enters through `Equity` (a donation, an opening balance), which has its own sentence. So the page always says the rest, and never "because".
- The line (`_trend.erb`) is SVG and CSS from the server, because `poll.js` swaps the page and runs no script. It is in the color of the text, and its scale (`Trend`) does not start at zero, because it compares each month with the others, not with zero. `Reports.worth_over` gets every month in one query: never add a query for each month to this page.
- In January the sentences tell the year that closed. With no end of last year in Patrimonio, they compare nothing and say what is left.
- The queries run once for each version of the ledger (`App.kept`, see `patrimonio.md`), so the page can poll. When rledger fails, the page shows the error in place of the numbers, and still what waits.
- "Subir PDF" must not be prominent, because the PDFs come from the iOS Shortcut.

## The first categories (`app/categories.rb`, `lib/categories.rb`)

`/categories` comes after the first account (see "An account that is not in the ledger" in `bandeja.md`). It is for a ledger that opens no `Expenses` or `Income` account but `Expenses:FIXME`. Else it goes to the Dashboard, so it never edits categories in use. `Categories.account` makes an account from a name, and `LedgerAccounts.openable?` is the check before the name goes into an `open` line. Its line on the Dashboard is "pending", because the menu counts each "missing" line.

## The statuses (`app/dashboard.rb`)

`Dashboard` computes a status for each open account on each request, for the first page, Cuentas and the counts of the menu. Its columns are the newest period that some account has closed, and the one before it, which the person still works on for days.

An account closes on its `cutoff_day` (31, or none, means the last day of the month). The statement belongs to the month 15 days before the closing date, the same rule as the classifier.

The status of a cell, in order: a queued or running job of the statement wins over everything, also over the file that an overwrite replaces. Then "N por revisar". Then "saldo no cuadra" (an `E2001` in the file, only for `Default` and `Multi`), or "falta octubre 2026" when a month is missing before it (`Dashboard.gap`). Then "listo". Without a file: "falló", "falta", or the closing date while the period has not closed. The cells read the newest job of each label, so a retry hides the failure before it.

The first confirmed upload with a printed period end fills in `cutoff_day`. The job never overwrites it, so a hand edit wins.

## Cuentas (`app/accounts.rb`)

- `/accounts/<Key>` lists the PDFs of the account from the bucket, with a row for each gap. An account with `closed: true` has no gaps after its last PDF. A bucket error shows on the page, with status 502.
- `/accounts/<Key>/config` edits only the block of the account in `accounts.yaml`. `AccountBlock` cuts it by line range, so the comments in the rest of the file stay. The key cannot change.
- `/files` (Archivos) lists what `LedgerFiles.all` gives outside `accounts/`, and `accounts.yaml`. A file that nothing includes does not show, because rledger never reads it.
- An account key matches `Config::ACCOUNT_KEY`, because it becomes a directory and the start of file names. `Config.accounts` skips any other key, and the forms refuse it.
- `/accounts/new` adds one account for the Default pipeline: the block, and an `open` line unless one exists. The other pipelines need extra accounts, so they use `/accounts/yaml`.
