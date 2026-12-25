# CLAUDE.md

Guidance for Claude Code in this repository. The code shows what each part does. This file gives what the code does not show: the layout outside the repo, the decisions and their reasons, and the traps.

## What this is

Dineritos is a Ruby 4.0 web app. It turns statement PDFs from banks, cards and brokers into Beancount. It runs Sinatra on Puma in one process. Each ledger is a git repo. A SQLite file holds the users, the ledgers and the model usage.

The flow:

1. The person uploads a PDF.
2. The app finds the account and the period, and the person confirms them.
3. A background job extracts the transactions with a model (OpenAI or Anthropic), applies the rules of the account and writes a `.beancount` file.
4. The job adds the file to the ledger, with the dollar rates of the closed months that are missing, then commits and pushes.

Claude can also read a ledger, through the MCP server at `/api/mcp`.

A ledger also keeps the person's tax documents (CFDI), which `bin/cfdi` brings from the SAT, on the person's laptop. Facturas shows them by tax year. They do not touch the ledger repo.

The ledger is a separate git repo. The PDFs live in an S3-compatible bucket, or on disk when no bucket is set. The user docs are in Spanish: `README.md`, `docs/setup.md`, `docs/ledger.md` and `docs/rules.md`.

## Commits

- Escribe los mensajes de commit en español, simples y concisos.
- Work on local `main`. The user pushes when they decide to. Do not open a pull request for each change.
- Before you write code that runs git, read "Git subprocesses".
- A change in behavior updates, in the same commit, the text that describes it: this file, `.claude/rules/` and the docs in Spanish.

## Commands

```bash
bundle exec rake test && bundle exec rubocop    # both must pass before a commit (bin/test runs both)

bin/dev                                          # the app on http://localhost:3000; sign in as admin@localhost, the link is in the terminal; reads .env (see .env.example)
bin/demo-ledger tmp/demo --persona contractor --income 65000   # a fake ledger with three banks, 24 months, rules, PDFs and a job log
LEDGER_DIR=tmp/demo/ledger bin/dev               # the app on that fake ledger

kamal deploy                                     # deploy a code change; needs 1Password unlocked (see Operations)
kamal app exec --reuse '<cmd>'                   # run a command in the production container
```

Without `LEDGER_REPO` in `.env`, `bin/dev` keeps its data in `~/.local/share/dineritos`, and the first run creates a ledger there. With it, the data is in `tmp/dev`. The boot stops, and lists the `.beancount` files that it sees, when a ledger that waits for adoption (see "Outside the ledger") has no main file.

## Where things live

This repo:

```
config.ru     runs the migration, then starts App behind Login, Admin, Ledgers and LedgerScope
app/          the Sinatra process: App, its route files, Dashboard, Jobs, views/
public/       style.css, menu.js, reports.js, editor.js, charts.js, poll.js, passkeys.js, the app icon (icon.svg, favicon.ico, apple-touch-icon.png), and the vendored d3 files
lib/          the pipeline, with no Sinatra; lib/dineritos.rb requires the rest
prompts/      one directory per prompt type: spec.json, instructions.txt, schema.json
db/           the SQLite schema, one <n>_*.sql per version
templates/    ledger/, the seed that bin/new-ledger copies
bin/          dev, test, new-ledger, demo-ledger, signin-link, backup, restore, backup-host, cfdi (and cfdi-fetch, the old way), cfdi-reread
cfdi/         the code of bin/cfdi, which runs on a laptop with an e.firma: not part of the app, and not in the image
config/       deploy.yml, puma.rb
test/         mirrors app/ and lib/; fixtures/ holds sample statements and prompts
```

### The ledger repo

The ledger is a private repo on GitHub. `CLAUDE.local.md` (git-ignored) has its URL and the other private values. `bin/new-ledger` creates a ledger from `templates/`. On an existing ledger, it adds only the missing `config/` files.

The ledger has three copies:

| Copy | Where | Who writes |
|---|---|---|
| Laptop | A clone with an SSH remote | The user, by hand: pull with rebase, commit, push. |
| Droplet | `/data/ledgers/<id>/repo` in the container, SSH remote with the ledger's deploy key | The app: jobs, editors and rule runs. |
| GitHub | origin | Nobody directly. |

The app keeps its copy in sync like this:

- Each job pulls with rebase before it starts, and commits and pushes at the end.
- `LedgerRepo#commit_and_push` pulls with rebase again between the commit and the push, because the laptop can push in the meantime.
- A rebase conflict aborts the rebase and raises. The commit stays local.
- A clone with no remote (a setup on the laptop only) skips the pull and the push.
- The "Actualizar" button on the report pages runs a pull.
- In "Varios cambios", the saves of a person stay uncommitted in the clone until "Guardar todo".

Layout of a ledger clone (`Config.ledger_dir`, the repo of the current ledger). `Config` derives each path from it:

```
main.beancount            the main_file of the ledger's row: options, opens, and one `include` per statement
account_opens.beancount   optional; when it exists, new `open` lines go here and not in the main file
config/accounts.yaml      account key → beancount_account, openai_prompt_type, converter_type, description, cutoff_day, closed
config/rules/<Key>.yaml   the rules of one account; the name keeps spaces ("BBVA TDC.yaml")
accounts/<Key>/<Key> YYMM.beancount   and the .json next to it
```

A ledger made before the prompts moved into the app still has `config/prompts/`. Nothing reads it.

`YYMM` is the month that holds most of the days of the statement. The user's own ledger is older than the template. Its main file is `moneys.beancount` (the migration took it from `LEDGER_MAIN_FILE` in `deploy.yml`), and it includes other files. Beancount does not care which file holds an entry, so the app appends to the main file.

A change to the rules or the accounts is a commit in the ledger, not a deploy. The app reads those files on each request and each job. The droplet gets the change at its next pull. A change to a prompt or a model name is a deploy: the prompts are in `prompts/` of this repo, the same for every ledger, because the app pays for the model and so it chooses the models. To pull every ledger from the shell:

```bash
kamal app exec --reuse 'bundle exec ruby -Ilib -e "require %q(dineritos); Dineritos::Ledger.all.each { |l| Dineritos::LedgerRepo.for(l).pull }"'
```

### Outside the ledger

On the volume (`DATA_DIR`, which is `/data` in production):

- `dineritos.sqlite3`: the users, the ledgers, the sign-in and API tokens, the passkeys, one usage row per model call, and the tax documents of each ledger. The schema is `db/*.sql`.
- `ledgers/<id>/repo/`: the clone of each ledger.
- `ledgers/<id>/jobs.jsonl`: the append-only job log of that ledger.
- `ledgers/<id>/pending.jsonl`: the held saves of "Varios cambios". The mode is on while the file exists.
- `ledgers/<id>/incoming/<token>/`: one directory for each upload, with `<original name>.pdf` and, after the classifier, `classification.json`. A successful job removes it.
- `ledgers/<id>/suggestions/<Key> YYMM.json`: Revisar's guesses for one statement (see Revisar). The backup leaves them out, because they are made again by one click.
- `ledgers/<id>/pdfs/`: the PDFs, when no bucket is set.

Before the database, the volume held one ledger: `ledger/`, with `jobs.jsonl`, `incoming/` and `pdfs/` next to it. At boot, `Migration` makes the admin from `ADMIN_EMAIL` when there is no admin. When there is no ledger, it also adopts that old ledger (`LEDGER_DIR`, by default `DATA_DIR/ledger`): one row, and each file moved by a rename. A second boot does nothing.

In the bucket, which other apps share: `<pdf_prefix>/accounts/<Key>/<Key> YYMM.pdf`. The app was called Frijolero until December 2026, and its folder in the bucket keeps that name, because a rename would move every PDF and XML. The adopted ledger has the prefix `frijolero`, the one that every key had before. A new ledger gets `frijolero/ledgers/<id>`. `Config.pdf_key` is the only formula for that key. The XML of a tax document is at `<pdf_prefix>/cfdi/<uuid>.xml` (`Config.cfdi_key`).

## The rest of the guidance (`.claude/rules/`)

Each area has a file in `.claude/rules/`. A file loads when a file of its `paths` is read or edited, not at the start. A search does not load it. So read the file of an area before a design talk or a review there. A "(see X)" names a section, and this table says which file has it.

| File | Sections |
|---|---|
| `signin.md` | `Login`, the email links, the passkeys |
| `ledgers-admin.md` | The pages outside a ledger (`Ledgers`, `Admin`, Mi cuenta), `/ledger`, `/tokens`, `Ledger.destroy`, `NewLedger` |
| `ui-design.md` | Design rules: the palette, the statuses, `orbit`, `poll.js`, the tables on a phone |
| `recientes-cuentas.md` | The first page (Dashboard), the statuses, Cuentas, Archivos |
| `bandeja.md` | Upload flow, Subidas (the Bandeja), "Without a click", Jobs |
| `statement.md` | Statement, Pipelines, Balances, Dollar rates, Converters |
| `cetes.md`, `alpaca.md` | CetesDirecto, Alpaca |
| `revisar.md` | Statement page, Revisar, Guesses |
| `rules-transfers.md` | Rules, Transfers |
| `editors.md` | Editors, the edit dialog, Splits, "A missing account" |
| `pending.md` | "Varios cambios": the saves that wait for one commit, `App#commit`, `App.pull`, `Pending` |
| `reports.md` | Reports, `LedgerFiles`, Journal, Charts, Errors |
| `patrimonio.md` | Patrimonio, the Resumen of Balance general: `NetWorth`, the groups, the levels, the kept months, the colors of the bands |
| `mcp.md` | `/api/mcp`, `LedgerTools`: what Claude reads of a ledger |
| `cfdi.md` | Facturas: the tax documents, `/api/cfdi`, `CfdiDocument`, `Cfdis`, `CfdiDetail` (the page of one document), `CfdiLinks`, `CfdiMatch` and `CfdiCandidates` (the `cfdi:` line that links a transaction to its document, and who writes it), `CfdiPayments` (a payment receipt and the invoices that it pays) |
| `cfdi-cli.md` | `bin/cfdi` and `cfdi/`: the SAT's service and its limits, the signed messages, the settings and 1Password, the screen |
| `llm.md` | `LLM`, the two clients, `Usage`, `PromptSpec` |
| `storage.md` | `S3`, `LocalPdfs`, `LedgerRepo`, `DB` |
| `operations.md` | Environment variables, Operations: deploy, secrets, memory, image, backups, bucket rules |

The trust boundaries. Read the file before you change one:

- `LedgerScope`: a ledger page answers only its owner (Request side, in this file).
- `App#api_scope`: a token opens only the `/api/` routes of its scope (`signin.md`).
- `LedgerTools`: a query, an account and a date from a model go to rledger (`mcp.md`).
- `CfdiDocument`: an XML from a person goes to a parser, at the intake and again when its page opens, and its UUID becomes a key of the bucket (`cfdi.md`).
- `Config::ACCOUNT_KEY`: an account key becomes a directory (`recientes-cuentas.md`).
- `LedgerEdit`: the `file` and the `line` of a save stay inside the ledger (`editors.md`).
- `/facturas/<uuid>/ligar`: the document of the URL, and no value of the form, goes into the `cfdi:` line of a transaction (`cfdi.md`).
- `/facturas/por-ligar` and `/facturas/por-ligar/recibos`: a save writes only a pair or a move that the server finds again; the form chooses among them (`cfdi.md`).
- `LedgerAccounts.openable?`: a name from a form goes into an `open` line (`editors.md`).
- `LedgerFiles`: rledger reads nothing outside the ledger (`reports.md`).
- `/journal?account=`: a value from the URL goes into a query (`reports.md`).
- `LedgerRepo#clone` and `#add_remote`: the URL of a remote (`storage.md`).

## Architecture

### Request side (`app/`)

- `app/app.rb` holds the settings, the collaborators, the dashboard and the job pages. Each other file in `app/` reopens `App` for one area. `app/` is the only place that requires Sinatra.
- `App` has seven collaborators: `jobs`, `inbox`, `inbox_worker`, `client`, `s3`, `repo` and `reports`. `jobs` and `inbox_worker` exist once per ledger, because each holds a thread. `inbox`, `repo` and `s3` are built for the current ledger on each call. Tests replace a collaborator through its `attr_writer`, and that one then serves every ledger.
- The current ledger (`lib/ledger.rb`) is per thread: `Thread.current`, not `Fiber[]`, which a new thread inherits. Without one, a ledger path raises `NoLedger`, so code that forgot it fails instead of reading another ledger. `LedgerScope` sets it for each request, and `Ledger.with` clears it at the end. The job body and the Bandeja worker set it with `Ledger.with`, from the ledger of the request that queued them.
- Each ledger page is under `/l/<id>/`. `LedgerScope` (`app/ledger_scope.rb`), between `Login` and `App`, is the trust boundary:
  - The ledger must exist and belong to the signed-in user. Else the answer is 404, the same for an unknown id and for the ledger of another user, admin included. `test/app/isolation_test.rb` tries each route of `App` against another user's ledger.
  - It moves `/l/<id>` into `SCRIPT_NAME`, so the routes of `App` keep their plain paths.
  - A ledger with no `repo/` yet (an own repo that is not connected) goes to its connect page.
  - A GET to a path from before `/l/<id>/` (a bookmark) goes to the same path in the user's first ledger. Any other method there is a 404, so a stale form cannot post to the wrong ledger.
  - `/api/` keeps its path and runs in the ledger of its token.
  - Its 404 (`LedgerScope.not_found`) is also the 404 of `Admin` and `Ledgers`.
  - Puma gives `PATH_INFO` as a binary string, and SQLite compares a binary string as a BLOB, which matches nothing. So a value from the path goes to SQLite as UTF-8.
- Paths in `App` stay plain (`/accounts/AMEX`). A link gets the prefix where it is written into HTML: `ledger_path('/accounts')` in a view, or in a helper that writes an `<a>`. `set :prefixed_redirects, true` adds it to every redirect. The JavaScript reads it from `<meta name="ledger-root">` in `_head.erb`. A value that comes back to the server and is compared with plain paths stays plain: the hidden `back` field and the `action` local of the editors. The static files and `/logout` stay outside the prefix.
- The views are standalone ERB pages in Spanish, with no layout. Each page calls the `head` and `menu` helpers.
- `Ledger.lock(id)` is one reentrant lock per ledger. It covers each git operation and each write to the ledger's files: the job's pull, its writes and commit, the editor saves, the account forms, "Aplicar reglas", "Actualizar", and the reports from the include walk through rledger. It never covers a model call. A read of HEAD or of the origin needs no lock.
- A save of a person ends in `App#commit`, and a pull goes through `App.pull`. In "Varios cambios" the first holds the commit, and the second commits the held saves before it pulls (`pending.md`).

## Git subprocesses

`GIT_DIR`, `GIT_WORK_TREE` and `GIT_INDEX_FILE` override `chdir:`. When they are set, a test that runs git in a temporary directory commits to this repo instead. It happened once. `test/ledger_repo_test.rb` has the regression test.

- In `lib/`, every git call goes through `LedgerRepo#git`. It runs git with a clean environment (`unsetenv_others: true`): `PATH`, `HOME` and `TZ`, plus `GIT_SSH_COMMAND` with a deploy key. So no `GIT_*` variable and no secret of the app reaches git or ssh.
- The tests that run git themselves set every `GIT_*` variable to nil.

Before you commit new code that runs git:

1. Run `GIT_DIR=$(pwd)/.git GIT_WORK_TREE=$(pwd) bundle exec rake test`.
2. Make sure that `git log -1` did not change.

## Operations

If `kamal` or `ssh` fails with `promptError` or "communication with agent failed", ask the user to run the command with the `!` prefix. If a failed deploy leaves a lock, run `kamal lock release`.

## Tests

- Minitest and rack-test: about 1400 tests in about 40 s. `test/` mirrors `app/` and `lib/`.
- New behavior gets a test that fails without the change. A bug fix starts with a test that shows the bug.
- A change is done when a test or an observed output shows it, with its error path. Say what was not checked.
- `with_ledger_dir` makes a temporary ledger, in a fresh `DATA_DIR`, the current ledger of the test thread. A setup uses `enter_test_ledger` and `leave_test_ledger`. `with_db_ledger` also writes the owner and the ledger as rows.
- No test writes into `prompts/`: `Config.prompts_dir` is the real folder. Use `test/fixtures/prompts`, or a copy of it in a temporary directory. Web tests call `App` directly, with fake collaborators. `test/app/app_test.rb` and `test/app/isolation_test.rb` load `config.ru`, for the auth and the ledger wiring. A web test gets a page as production serves it with `'SCRIPT_NAME' => LEDGER_ROOT` in the env, and `assert_ledger_links` fails on a link that leaves the ledger.
- `test_helper.rb` sets `RACK_ENV=test` before it loads the app. Sinatra reads the environment when `sinatra/base` loads, and with any other value its host authorization answers 403.
- No test uses the network.
- `Config.accounts` is read on each call and never memoized. The first deploy cached `{}`, because it started before the volume had a ledger.

Some tests commit in a temporary repo, and they read the global git config. If `commit.gpgsign` is on and 1Password is locked, they wait for approval. To prevent this, run `HOME=$(mktemp -d) bundle exec rake test`.

## Known rough edges

1. There is one worker thread per ledger. A second upload to the same ledger waits for the extraction in front of it.
2. A `closed: true` account leaves the dashboard. Its history stays on its page, which Cuentas links to.
3. While a job commits and pushes (a few seconds), the next page that must run the error check waits for the ledger's lock.
4. Invitation links count toward the limit of 5 links an hour of that person.
