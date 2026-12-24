---
paths:
  - "app/dashboard.rb"
  - "app/accounts.rb"
  - "lib/account_config.rb"
  - "lib/account_block.rb"
  - "lib/new_account.rb"
  - "app/views/dashboard.erb"
  - "app/views/account*.erb"
  - "app/views/_account.erb"
  - "app/views/_cuentas.erb"
  - "app/views/_closing.erb"
  - "test/app/dashboard_test.rb"
  - "test/app/accounts_test.rb"
  - "test/account_config_test.rb"
  - "test/account_block_test.rb"
  - "test/new_account_test.rb"
---

# The Dashboard and Cuentas

## Dashboard (`app/dashboard.rb`)

The upload is one plain button, "Subir PDF" on Subidas, never yellow: the user sends the PDFs from the iOS Shortcut, and wants the upload at hand but not prominent (December 2026).

The table of the last two statements (`_recent.erb`) is on the Dashboard and on Cuentas, where it also has the settings and the rules of each account. "Recientes" is its name in the code and in these notes. The Dashboard keeps it only until it says in words what is pending, the net worth and the year (decided in December 2026).

`Dashboard` computes a status for each open account on each request. Its two columns are the newest period that some account has closed and the period before it. An account closes a statement on its `cutoff_day` (31, or none, means the last day of the month). That statement belongs to the month 15 days before the closing date, the same rule as the classifier. Before the cutoff, the column shows the closing date ("cierra el 9 nov", `AccountConfig.closing`).

The user opens Recientes to upload a missing statement and to open a new one. They keep the older column, because they work on the last period for 10 to 12 days after the month starts (asked in November 2026). So each cell says what to do:

- "listo": the statement has no row for Revisar. It links to the statement.
- "N por revisar", with ▲: the statement has N rows for Revisar. It links to Revisar, or to the statement for a pipeline without rules. The count parses every statement of the two periods on each request: 4.6 ms for the 13 statements of the real ledger.
- "saldo no cuadra: 377.00 MXN", with ▲: nothing is left to review, and the balance line of the statement fails (an `E2001` of `App.ledger_errors` in its file). The amount is the gap to look for in the PDF, and the title gives both sums. Only for `Default` and `Multi`, whose line `StatementBalance` writes (see Balances).
- "falta" links to `/upload`, and "falló" to the failed job.
- "○ en cola" or "◐ corriendo": a job of that statement is queued or running. It links to the job, and it wins over every other status, also over the file that an overwrite replaces.

The cells read the newest job of each label, so a retry hides the failure before it.

Over the table, "▲ Transferencias sin pareja: 10,000.00 MXN" shows while `Assets:Transfers` (`Dashboard::TRANSFERS`) is not zero today, and links to its journal (see Transfers). It is one rledger query per load, so Recientes now waits for the ledger's lock during a commit. Without rledger, or with a ledger that `LedgerFiles` refuses, the line does not show and the page serves.

"listo" and the closing date are muted, so the red cells are the things to do. The rules links are only on Cuentas. The first confirmed upload with a printed period end fills in `cutoff_day`. The job never overwrites it, so a hand edit wins.

## Cuentas (`app/accounts.rb`)

- `/accounts/<Key>` lists the PDFs of the account from the bucket. Each period between the oldest PDF and the newest closed period gets a row, so a gap shows as missing. A bucket error shows on the page, with status 502.
- `/accounts/<Key>/config` edits only the block of the account in `accounts.yaml`. `AccountBlock` cuts the block by line range, so the comments in the rest of the file stay. The key cannot change.
- `/accounts` is the table of Recientes with Configuración and Reglas for each account, then the closed accounts. Before December 2026 it was tiles with the descriptions and no status; the user approved the table in the mocks of the new menu.
- `/files` (Archivos) lists the main file, then each file that the main file includes, at any depth, outside `accounts/`, to its editor at `/files/<path>`, and then `accounts.yaml` (`/accounts/yaml`, which marks Archivos in the menu). The list comes from `LedgerFiles.all`, which starts at the main file. A file that nothing includes does not show, because rledger never reads it.
- An account key matches `Config::ACCOUNT_KEY`: letters, numbers, spaces, `.`, `_` and `-`, and not `.` or `..`. The key becomes a directory and the start of file names, so `Config.accounts` skips any other key, and the new-account form and the `accounts.yaml` editor refuse it.
- `/accounts/new` adds one account for the Default pipeline. `NewAccount` appends the block and an `open` line, unless a line already opens that account. The other pipelines need extra accounts, so they use `/accounts/yaml`, the editor for the whole file.
