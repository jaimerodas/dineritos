---
paths:
  - "app/uploads.rb"
  - "app/inbox.rb"
  - "app/jobs.rb"
  - "lib/classifier.rb"
  - "prompts/classify/**/*"
  - "public/reports.js"
  - "app/views/inbox.erb"
  - "app/views/upload.erb"
  - "app/views/_upload.erb"
  - "app/views/job.erb"
  - "test/app/uploads_test.rb"
  - "test/app/inbox_test.rb"
  - "test/app/jobs_test.rb"
  - "test/classifier_test.rb"
---

# Uploads, the Bandeja and the jobs

The page is Subidas (`/inbox`): Pendientes, which the code calls the Bandeja, and Anteriores. The app never says "Bandeja". It calls a job a "corrida".

## Upload flow (`app/uploads.rb`)

1. `POST /upload` (the form) and `POST /api/upload` (the iOS Shortcut, JSON answers, errors included) save each PDF in `incoming/<token>/` and answer at once. If one file is not a PDF, nothing is saved.
2. A file named `<Key> YYMM.pdf` with a known key needs no model and no queue. Any other costs one model call with the `classify` prompt.
3. The period is the month of the midpoint of the printed start and end. A doubtful answer is `unknown`.
4. The person confirms with Procesar, or corrects the answer in the sheet of the row. Some uploads need no click (see below).
5. Procesar queues a job. "Guardar solo el PDF" only puts the PDF in the bucket, during the request.

- Every action refuses an upload that a queued or running job holds (`waiting_item!`). Procesar and "Guardar solo el PDF" also refuse a label that a job is writing (`Jobs#pending`), and an existing statement without Sobrescribir (`inbox_choice`). The job checks that again after its pull.
- A refusal is never a bare page: `refuse` renders the Bandeja with 422, and opens the sheet again with what the person sent.
- A button that waits on the server has `data-busy`, so a second click sends nothing.
- With no account in `accounts.yaml`, every `/upload` route goes to `/accounts/new`, and the API answers 422.

## Bandeja (`app/inbox.rb`)

- `Inbox` only reads and writes the disk. `Inbox::Worker` is a thread for each ledger, apart from the job worker.
- A model error becomes the answer in Spanish (`LLM.reason`), never the provider's text, which can hold ids.
- An upload with the same bytes as an answered one copies its answer, with no model call. "Clasificar otra vez" works only on an answer that failed, because a call costs money.
- A choice that the person makes before the classifier answers wins (`Inbox#record_first`, a hard link that fails when the file exists).
- Procesar writes the choice into `classification.json` before it queues the job, so a failed job leaves the row as the person set it.
- The order is the time of the upload: the mtime of the PDF, which the job keeps as `uploaded_at` because it deletes the PDF.
- Anteriores has the newest corrida of each statement (`left_inbox`). A corrida of guesses is not an upload, so it is not there.
- A ready row says "por confirmar", because "listo" means done on Cuentas.
- At the owner's cap (`Usage.capped?`) or without a key, nothing calls the model and no button offers it (`model_ready?`). A `<Key> YYMM.pdf` name, "Guardar solo el PDF" and the jobs already queued still work.

### Without a click (`App.auto_process`)

After the worker saves an answer, `auto_process` does what Procesar does, with overwrite off, when the row is ready, there is a key and room under the cap, and one of these is true:

- The file is named `<Key> YYMM.pdf`.
- It is the statement that the dashboard expects next: the account has a `cutoff_day`, the period is its last closed one, and the printed end is the closing date or the day after (`App::CUTOFF_SLACK`). Never accept the day before: a statement that closes on the 31st, read as an account that closes on the 1st, would pass.

The gate is the dates, not a confidence score of the model. A row that fails a check, or an exception, keeps the reason in `classification.json` (`waits`).

## Jobs (`app/jobs.rb`)

Each ledger has one queue, one worker thread and its `jobs.jsonl`. A boot marks the jobs left `queued` or `running` as failed. `Log.sink` is per thread. The log is in UTC, and the pages show local time.

The body of a job, in order: `App.pull`, `Statement#process` (whose block sets the cutoff day, the rates, and commits and pushes), the removal of the upload directory, and Revisar's guesses. The pull and the writes hold the ledger's lock. The model calls do not.

"Reintentar" needs `retryable_upload`: the PDF is still there, which means that the job failed at the extraction or before, the statement does not exist, and no job has its label. A retry runs with overwrite off and does not record the cutoff day.
