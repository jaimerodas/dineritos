---
paths:
  - "app/pending.rb"
  - "lib/pending.rb"
  - "app/views/_pending.erb"
  - "test/app/pending_test.rb"
  - "test/pending_test.rb"
---

# Varios cambios (`app/pending.rb`, `lib/pending.rb`, `app/views/_pending.erb`)

"Varios cambios" is a mode of one ledger. While it is on, a save of a person writes and checks the ledger as always, and does not commit. "Guardar todo" then makes one commit and one push of everything. The user asked for it in December 2026: an edit from the journal or a statement was one commit and one push each, about 1 s for each of the two connections to GitHub, and the user wanted one sitting of edits, across files, as one commit.

- The queue is the uncommitted files of the clone. So every page shows the held saves, the next edit reads the file as the last one left it, and a second edit of one transaction is the way to change a held save. A queue in the browser would need its own drawing of the pending rows, and its line numbers would go stale with the first split.
- The mode is on while `ledgers/<id>/pending.jsonl` exists (`Config.pending_file`). The file has the commit message of each held save, a JSON string per line. One held save commits with its own message. More commit as "N cambios", with the first line of each in the body.
- `App#commit` is the end of each save of a person: the edit dialog and the file editor, Revisar, "Aplicar reglas", the YAML editors, the account forms. It commits and pushes, or adds a line to the list. A new save of a person calls it, never `repo.commit_and_push`.
- A held save runs the same check as any save, so a missing account or a bad split is refused at once, in its dialog.
- git refuses to pull over uncommitted changes. So `App.pull` first commits the held saves, locally, as a commit of their own (`Pending.flush`), and empties the list. The mode stays on. It is the first step of a job, and it is "Actualizar". The rename of a ledger and the change of its main file flush too, because their row changed already.
- "Guardar todo" (`POST /pending/save`) flushes, then pulls and pushes (`LedgerRepo#sync`), then ends the mode. It always syncs, so a commit that a flush left local goes up. When git fails, the commit stays local, the mode stays on, and the bar offers "Reintentar".
- "Descartar" (`POST /pending/discard`) puts the clone back at its last commit (`LedgerRepo#discard`: `reset --hard` and `clean -fd`) and ends the mode. It asks once more, with a `<details>`, because not every page loads a script. With the mode off it touches nothing.
- There is no discard of one save or of one file. A save can touch two files (a transaction, and the `open` line of "Abrir la cuenta y guardar"), and half of it would leave a ledger with an error. To undo one save, edit it back.
- The bar (`_pending.erb`) is at the top of every page, beside the menu, and stays at the top of the window. Its `back` is a plain path of the ledger (`PENDING_BACK`), so a redirect never leaves the host. The switch that turns the mode on is on the two pages with an edit dialog: the journal and Ver of a statement. It is a button of one icon (`PENDING_ICON`, see `ui-design.md`), because the words took too much room next to the search and the views.
- The bar's class is `held`, not `pending`: `.status.pending` is the status of a statement that has not closed.

Known edges:

- A save made while a job waits for its model call rides in the job's commit: the job's `git add -A` takes every file. The list then names saves that are already committed, and "Guardar todo" finds nothing left to commit.
- The list counts saves, not changes. A save that changed nothing, and a second save of one transaction, are a line each.
- The held saves are not in the export of `/ledger` or in the backup, which hold commits. They are on the volume only.
- A page that follows a running status (`poll.js`) swaps only `<main>`, so its bar is the one of the first load.
