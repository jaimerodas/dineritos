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

The page of all this is Subidas (`/inbox`), with two lists: Pendientes, which is the Bandeja, and Anteriores (the user joined the Bandeja and the Bitácora in one page, December 2026). "Bandeja" is only a name in the code and in these notes: the app says Subidas. `/jobs`, the old Bitácora, redirects there.

## Upload flow (`app/uploads.rb`)

1. The web form (`POST /upload`, field `pdf[]`) and the iOS Shortcut (`POST /api/upload`, field `pdf`) save each PDF in `incoming/<token>/` and queue it for `Inbox::Worker`. They answer at once: the form redirects to `/inbox`, and the API answers 202 with the URL of the Bandeja of its ledger. If one file is not a PDF, nothing is saved, and the form shows again and names the file.
2. A file name like `<Key> YYMM.pdf` with a known key needs no model, so the request answers it at once (`Inbox::Worker#work`), and it does not wait in the queue behind the model calls. Any other name costs one model call with the `classify` prompt. Without a model key, the answer is an error that names the key variable, and the sheet of the upload offers only "Guardar solo el PDF" and Descartar.
3. The classifier takes the period from the midpoint of the printed start and end, so AMEX Aug 4 to Sep 3 is `2608`. A doubtful answer becomes `unknown`.
4. The Bandeja shows the answer. The person processes it with one click, or corrects it in the sheet of the upload. The next statement of an account needs no click (see Bandeja). If that statement exists, the button of the row is Sobrescribir. The sheet always has the box "Sobrescribir si ya existe", because the person can correct the answer to a statement that exists. Without overwrite, Procesar queues nothing. The job also refuses an existing statement, because its pull can bring one after the queue.
5. "Procesar" (`POST /inbox/process`) queues a job and goes back to the Bandeja, which follows the job. "Guardar solo el PDF" (`POST /inbox/backup`) puts the PDF in the bucket during the request and removes the upload. It skips the model, the ledger and the job log. Its redirect names the statement (`?guardado=`), and the Bandeja says where the PDF went. Descartar does the same (`?descartado=`).

Procesar and "Guardar solo el PDF" both write the PDF of a statement, so both refuse (`inbox_choice`):

- an upload that a queued or running job holds, and a label that a job is writing (`Jobs#pending`). A stale sheet or a second tab sent a second job before, which failed with "ya existe" and showed a good statement as failed (audit of November 2026).
- a statement that exists, without Sobrescribir.

Descartar and "Clasificar otra vez" also refuse an upload that a job holds (`waiting_item!`). A refusal is never a bare page: `refuse` renders the Bandeja with status 422 and the message. When the request came from a sheet (it has `account[token]`), that sheet opens again (`data-open`), with the message and the fields that the person sent. Else the message is over the list. The sheet's fields are `required`, and Periodo has `pattern="\d{4}"`, so the browser catches an empty field first.

The buttons that wait on the server have `data-busy`. `reports.js` writes that word on the button and makes the form `inert`, so a second click sends nothing. The `pageshow` event restores them when the back button shows the page from the cache.

- With no account in `accounts.yaml`, a filter sends every `/upload` route to `/accounts/new`, and `/api/upload` answers 422. So no model call can happen before the first account exists.

## Bandeja (`app/inbox.rb`, `/inbox`)

The Bandeja holds the uploads that wait for a person. The API answers in JSON, errors included, because a Shortcut reads a body more easily than a status. The person confirms each upload, except the next statement of an account (see "Without a click" below).

- `Inbox` only reads and writes the disk. A page that counts the Bandeja starts no thread.
- `Inbox::Worker` is a second queue and thread for each ledger, apart from the job worker, so an extraction never holds up a classification. At boot, it queues each upload that has no `classification.json`. A model error becomes the answer (`{"error": …}`), in Spanish: the first line of its `LLM::POLICIES` entry (`LLM.reason`), never the provider's own text, which is English and can hold ids. The worker goes on, also after a bad key. An upload with the same bytes as another upload with an answer takes a copy of that answer, with no model call, so the two show as repetido. A `<Key> YYMM.pdf` name skips that copy: the name is the person's choice. On such a row, "Clasificar otra vez" (`POST /inbox/classify`, with a model key) removes the answer and queues the upload again. It refuses an answer that did not fail, because another call costs money.
- `Inbox#rows` leaves out each upload that a queued or running job holds. Each row has one status: classifying, error, busy (a queued or running job has its label), failed (its newest job failed), unknown, exists, repeated (two uploads with the same account and period) or ready. A ready row is "▲ por confirmar", because "listo" means done on Cuentas. A busy row says "repetido" and "Ya hay una corrida de …", and has no Procesar.
- `inbox_lists` gives the two lists, each with the newest upload first. Pendientes has the uploads that wait, the uploads that a job holds (`Inbox#held`), and a job that still runs after its PDF is gone. It is not called "Por confirmar", because it also holds what is being read or processed.
- The order is the time of the upload: the mtime of the PDF. The job deletes the PDF, so it keeps that time as `uploaded_at`. So no row of Pendientes moves under the person until its corrida ends, and then it goes to the top of Anteriores or near it.
- Anteriores (`left_inbox`) has the newest corrida of each statement, from the whole job log. An upload that went on its own leaves its trace there (issue #14). By upload first and then by statement, so an upload that failed and was corrected to another statement leaves no "falló". A corrida of guesses is not an upload, so only its statement and its own page show it. The page shows 25 (`App::PREVIOUS`), because each row reads its statement, and "Ver las N" (`?todas=1`) shows the rest.
- A row of Anteriores has one button, Revisar or Ver, and the time of its end links to the corrida. A row with no statement to open (a failure, or an account that left `accounts.yaml`) has "Ver corrida".
- The button of a waiting row sends only `tokens`, so the answer of the classifier goes: Procesar, Sobrescribir (with a hidden `overwrite[token]`), Reintentar or "Clasificar otra vez". "Procesar los listos" shows when two rows or more are ready.
- Each waiting row also has a sheet: "Llenar a mano", or "Corregir" when the answer names a statement. The sheet is a `<dialog>`, with the PDF in a frame (`GET /inbox/<token>/pdf`) next to Cuenta, Periodo and Procesar. The rare actions, "Guardar solo el PDF" and Descartar, are only in the sheet.
- The sheet opens with the focus on Cuenta (`autofocus`). Descartar loses the PDF, so it asks once more in the sheet ("Sí, descartar"). Cancelar, Esc or any other close resets the fields of the sheet and that question (`reports.js`). With no model call possible (no key, or the cap), the first submit button of the sheet is hidden and disabled, so Enter in a field does not save only the PDF.
- Procesar writes the choice into `classification.json` before it queues the job. So a row whose job fails comes back as the person left it.
- A choice made before the classifier answers wins. The worker writes its answer with a hard link (`Inbox#record_first`), which fails when the file exists, and then it skips `auto_process`. An upload with an answer before its turn costs no model call.
- The page follows itself every 3 s (`poll.js`) while a row is classifying, and while a job holds an upload or runs on one that left. It holds still while a sheet is open.
- The dashboard shows "▲ N por confirmar" when uploads wait for a person. An upload that a job holds does not count. The menu has the same count beside Subidas, which opens the Bandeja.
- At the owner's monthly cap (`Usage.capped?`), the classifier makes no model call and answers `{"error": "Límite del mes"}`, and "Procesar" and "Reintentar" are refused. Subidas, Subir and the job page say so (`cap_note`, "Hasta el 1 de diciembre…"), and they offer no button that calls the model (`model_ready?`), as without a key. A `<Key> YYMM.pdf` name, "Guardar solo el PDF" and a job already in the queue still work. Subidas shows "Uso del mes: 1.20 de 3.00 USD" at its end.

### Without a click (`App.auto_process`)

After the worker saves an answer, `auto_process` does what Procesar does, with overwrite off, when every check passes:

- The row is ready. So the statement does not exist, and no other upload in the Bandeja has its label.
- No queued or running job has the label (`Jobs#pending`). Such a row is `busy`, not ready.
- There is a model key, and the owner is under the cap.
- The file is named `<Key> YYMM.pdf`, or the answer is the statement that the dashboard expects next: the account has a `cutoff_day`, the period is its last closed period, and the printed end is the closing date or the day after (`App::CUTOFF_SLACK`).

The checks come from a measurement on 68 PDFs of the user's ledger, in November 2026. Today's classifier gave the right account and period for all 68. 66 closed on the cutoff day, and 2 (Plata) on the day after. The day before never counts: a statement that closes on the 31st, read as an account that closes on the 1st, ends one day before that account's closing. OpenAI's Decisions API, on the same PDFs, got 56 of 68, and each miss was `unknown`. So the gate is the dates, not a confidence score.

A ready row that fails a check gets the reason in `classification.json` (`waits`), and the page shows "No se procesó solo: …". An exception in the step becomes the reason too, so the thread goes on. Procesar removes the reason. An old statement, which fills a gap, always waits for the click. So does the first statement of an account without a `cutoff_day`, and its job records the day.

## Jobs (`app/jobs.rb`)

Each ledger has its own `Jobs`: one `Queue`, one worker thread and its `jobs.jsonl`. So the jobs of one ledger run in order, and one ledger never waits for another. `Log.sink` is per thread, so two jobs at once keep their output apart. At boot, it marks the jobs left `running` or `queued` as failed. The job body is `App.pull` under the ledger's lock (it first commits the held saves of "Varios cambios", see `pending.md`), then `Statement#process`, whose block runs the cutoff day and `repo.commit_and_push("<Key> YYMM")` inside the lock of its writes, then the removal of the upload directory, then Revisar's guesses outside the lock (see Revisar). The body writes its output through `Log.sink`. The UI calls a job a "corrida".

A failed job shows "Reintentar" only when a model call can start (a key, and the owner under the cap) and `retryable_upload` is true:

- The job has an upload token. Jobs logged before the token existed have none.
- The account still exists.
- The `.beancount` of that statement does not exist, and no queued or running job has its label. A later success for the same label ends the retry, and so does a retry from the Bandeja.
- The upload directory still holds the PDF. `Statement` deletes it after the extraction, so a retry is possible only after a failure at the extraction, such as a 429.

The retry runs with overwrite off and does not record the cutoff day. A refused retry (a stale tab) shows the job page again with the reason. The job page names the month (`label_name`: "AMEX agosto 2026"), as the Bandeja does, and leads back to Subidas. While the PDF is there, the upload also shows in the Bandeja as failed, and Reintentar there is a retry too. A job of an upload keeps `uploaded_at`, the time of the upload, for the order of the Bandeja. The job log stores times in UTC. The pages show them in local time, with the status words in Spanish.
