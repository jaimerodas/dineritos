---
paths:
  - "bin/cfdi"
  - "cfdi/*"
  - "test/cfdi/*"
  - "test/fixtures/sat/*"
---

# `bin/cfdi` (`cfdi/`)

`bin/cfdi` runs on the person's laptop. It gets their tax documents from the SAT's Descarga Masiva web service, with their e.firma, and sends each XML to Dineritos. It is plain Ruby (3.2 or newer) with no gem, and not part of the app: `cfdi/` requires nothing of `lib/` or `app/`, and `.dockerignore` keeps it out of the image.

The e.firma stays on the laptop. In `cfdi/`, only `Efirma` holds the key, only a signature leaves it, and `Dineritos` (the client of the app) gets XML and nothing else. Nothing writes the bytes of a secret to disk.

- `bin/cfdi` (`Cli#sync`) asks Dineritos for the RFC and the latest day of each kind, presents one request to the SAT for each kind from 3 days before that day (a stamp can be 72 hours late), waits, saves the zips, and sends each XML. An e.firma of another RFC stops the run before the SAT.
- `bin/cfdi subir <zip or folder>…` only sends. `bin/cfdi configurar` asks the first questions again.
- The status is 0 when everything went, 1 when something failed, and 130 when the person stopped it.

## The SAT's limits (`Download`, `Requests`)

- The SAT gives the XML of the same dates twice, and never again (code 5002). A package too. So a request is presented once for each run. Do not add a retry that presents a request.
- `Requests` keeps each request in `solicitudes.json`. A request that still waits goes on in the next run with its id, and one that got its answer is not asked again.
- An answer that says neither "finished" nor "rejected" keeps the request waiting. Marked as failed, it would be presented again.
- A zip counts as sent only after every XML of the run went. To send a document again is safe.
- Metadata requests have no limit. The test of the first run uses one.
- The SAT goes back six years at most.

## The messages (`SatMessages`, `Sat`)

- The service is SOAP, signed over a canonical form. There is no XML library: each message is a string that is already in that form.
- The messages must equal, byte for byte, the ones of satcfdi, which the SAT accepts. `test/fixtures/sat/reference.py` makes them, and `test/cfdi/sat_messages_test.rb` compares. Change nothing there by taste.
- The retenciones are another host with the same messages and their own sign-in. A token of the SAT serves five minutes.

## The settings (`Settings`, `Vault`, `OnePassword`, `Setup`)

`~/.config/dineritos/cfdi.json` says where each thing is: a reference of 1Password (`op://…`), or a path for the certificate and the key. The password of the e.firma is never in it. A token that is not in 1Password is. `Setup` checks each answer on the spot.

## The screen (`Ui`, `Prompts`, `Board`)

- The text is Spanish. No gem draws it, but one is welcome when the need is real.
- In a terminal, a thread draws the block of a run again ten times a second (`Ui#live`). Into a pipe, a row is a line written once per change, which is what the tests read.
- While the block is on the screen, the keys are not shown and are thrown away. `Cli#call` gives the cursor and the echo back on each way out (`Ui#release`).
- A question with nobody to answer (the input ended) stops the run as Ctrl-C does. An empty answer would make it ask forever.
- Each waiting request must say what happens, for how long, and when the next check is.
