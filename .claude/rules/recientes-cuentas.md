---
paths:
  - "app/dashboard.rb"
  - "app/home.rb"
  - "app/accounts.rb"
  - "lib/account_config.rb"
  - "lib/account_block.rb"
  - "lib/new_account.rb"
  - "app/views/dashboard.erb"
  - "app/views/account*.erb"
  - "app/views/_account.erb"
  - "app/views/_closing.erb"
  - "test/app/dashboard_test.rb"
  - "test/app/accounts_test.rb"
  - "test/account_config_test.rb"
  - "test/account_block_test.rb"
  - "test/new_account_test.rb"
---

# The Dashboard and Cuentas

## The first page (`app/home.rb`)

First what waits, then the net worth and the year in words, with no chart.

- Each line says what waits, since when, and has the button that solves it (`home_lines`, in the order of `HOME_ORDER`). "Transferencias sin pareja" shows while `Assets:Transfers` (`Dashboard::TRANSFERS`) is not zero today.
- A missing or failed statement whose upload waits shows only as the upload.
- The net worth is the total of Patrimonio today, and the year is Estado de resultados of this year, so each number must match its page. A line names each currency with no price in pesos.
- The queries run once for each version of the ledger (`App.kept`, see `patrimonio.md`), so the page can poll. When rledger fails, the page shows the error in place of the numbers, and still what waits.
- "Subir PDF" must not be prominent, because the PDFs come from the iOS Shortcut.

## The statuses (`app/dashboard.rb`)

`Dashboard` computes a status for each open account on each request, for the first page, Cuentas and the counts of the menu. Its columns are the newest period that some account has closed, and the one before it, which the person still works on for days.

An account closes on its `cutoff_day` (31, or none, means the last day of the month). The statement belongs to the month 15 days before the closing date, the same rule as the classifier.

The status of a cell, in order: a queued or running job of the statement wins over everything, also over the file that an overwrite replaces. Then "N por revisar". Then "saldo no cuadra" (an `E2001` in the file, only for `Default` and `Multi`). Then "listo". Without a file: "falló", "falta", or the closing date while the period has not closed. The cells read the newest job of each label, so a retry hides the failure before it.

The first confirmed upload with a printed period end fills in `cutoff_day`. The job never overwrites it, so a hand edit wins.

## Cuentas (`app/accounts.rb`)

- `/accounts/<Key>` lists the PDFs of the account from the bucket, with a row for each gap. A bucket error shows on the page, with status 502.
- `/accounts/<Key>/config` edits only the block of the account in `accounts.yaml`. `AccountBlock` cuts it by line range, so the comments in the rest of the file stay. The key cannot change.
- `/files` (Archivos) lists what `LedgerFiles.all` gives outside `accounts/`, and `accounts.yaml`. A file that nothing includes does not show, because rledger never reads it.
- An account key matches `Config::ACCOUNT_KEY`, because it becomes a directory and the start of file names. `Config.accounts` skips any other key, and the forms refuse it.
- `/accounts/new` adds one account for the Default pipeline: the block, and an `open` line unless one exists. The other pipelines need extra accounts, so they use `/accounts/yaml`.
