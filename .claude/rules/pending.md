---
paths:
  - "app/pending.rb"
  - "lib/pending.rb"
  - "app/views/_pending.erb"
  - "test/app/pending_test.rb"
  - "test/pending_test.rb"
---

# Varios cambios (`app/pending.rb`, `lib/pending.rb`, `app/views/_pending.erb`)

"Varios cambios" is a mode of one ledger. While it is on, a save of a person writes and checks the ledger as always, and does not commit. "Guardar todo" makes one commit and one push of everything.

- The queue is the uncommitted files of the clone, so every page shows the held saves. The mode is on while `ledgers/<id>/pending.jsonl` exists. It has the commit message of each held save, a JSON string per line.
- `App#commit` is the end of each save of a person. A new save calls it, never `repo.commit_and_push`.
- git refuses to pull over uncommitted changes, so `App.pull` first commits the held saves locally (`Pending.flush`). Use it for every pull. The mode stays on. A rename of the ledger and a change of its main file flush too.
- "Guardar todo" flushes, syncs (`LedgerRepo#sync`) and ends the mode. It always syncs, so a commit that a flush left local goes up. When git fails, the mode stays on.
- "Descartar" puts the clone back at its last commit (`LedgerRepo#discard`: `reset --hard` and `clean -fd`). With the mode off it touches nothing. There is no discard of one save, because a save can touch two files, and half of it would break the ledger.
- `back` accepts only a plain path of the ledger (`PENDING_BACK`), so a redirect never leaves the host.
- The bar's class is `held`, because `.status.pending` is the status of a statement that has not closed.

Known edges:

- A save made while a job waits for its model call goes into the job's commit, because of its `git add -A`. The list still names it.
- The list counts saves, not changes.
- The held saves are not in the export of `/ledger` or in the backup, which hold commits.
- `poll.js` swaps only `<main>`, so the bar is the one of the first load.
