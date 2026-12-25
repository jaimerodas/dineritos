---
paths:
  - "app/facturas.rb"
  - "app/factura.rb"
  - "app/factura_impresa.rb"
  - "app/factura_ligas.rb"
  - "app/facturas_por_ligar.rb"
  - "app/factura_pagos.rb"
  - "lib/cfdi_payments.rb"
  - "db/8_cfdi_pagos.sql"
  - "app/views/_factura_ligas.erb"
  - "lib/cfdi_candidates.rb"
  - "lib/amount_words.rb"
  - "app/views/factura*.erb"
  - "app/views/_facturas_head.erb"
  - "lib/cfdi_document.rb"
  - "lib/cfdi_detail.rb"
  - "lib/cfdi_catalogs.rb"
  - "lib/cfdi_links.rb"
  - "lib/cfdi_match.rb"
  - "lib/cfdis.rb"
  - "db/7_cfdi.sql"
  - "test/cfdi_document_test.rb"
  - "test/cfdi_detail_test.rb"
  - "test/cfdi_links_test.rb"
  - "test/cfdi_match_test.rb"
  - "test/cfdis_test.rb"
  - "test/app/facturas_test.rb"
  - "test/fixtures/cfdi/*"
---

# Facturas (`app/facturas.rb`, `app/factura.rb`, `lib/cfdis.rb`, `lib/cfdi_document.rb`)

A ledger keeps the tax documents of one RFC (`ledgers.rfc`): the CFDI that it issued and received, and the CFDI de retenciones that it received. The pages show what the documents say. The app calculates no tax.

`bin/cfdi` gets the XML from the SAT on the person's laptop (see `cfdi-cli.md`) and posts each one to `POST /api/cfdi`. `Cfdis.store` parses it, puts it in the bucket, and writes one row in `cfdis` and one per line in `cfdi_lines`. The app never sees the e.firma: no code in `app/` or `lib/` reads a `.cer`, a `.key` or their password, and none must.

## The intake (`/api/cfdi`)

- Both routes start with `api_scope 'cfdi'`. The one thing that such a token reads is `GET /api/cfdi`: the RFC and the day of the latest document of each kind.
- POST answers in JSON: 201 new, 200 already there, 422 refused with the reason, 502 when the bucket fails. The bucket goes before the rows, so after a 502 the document can be sent again. `bin/cfdi` tries three times, because B2 fails an upload now and then.
- `CfdiDocument.parse` is a trust boundary: a size limit of 512 KB, no DOCTYPE (refused before REXML sees it), and a UUID that matches `CfdiDocument::UUID`, because it becomes a bucket key and a file name.
- The app does not check the SAT's signature. A false document shows only in the ledger of the person who sent it.
- The RFC must be the issuer or the receiver, and it sets the `direction` of the row. So `/ledger/rfc` refuses a change while the ledger has documents.

## The rows (`db/7_cfdi.sql`, `db/8_cfdi_pagos.sql`)

- Money is an integer of millionths of the document's currency. `Cfdis.pesos` converts with BigDecimal.
- `year` is the tax year: the pay date of a payroll receipt, the `Ejercicio` of a retención, and the date of any other document.
- A payroll receipt can hold two `Nomina` blocks, and the row adds them. Deducción 002 is ISR and 001 is IMSS.
- The total of an interest retención is not reliable: some banks put the real interest there, and others the nominal. Use its `Intereses` line.
- A payment receipt (type P) states a Total of 0 in `XXX`. Its row takes the amount, the currency, the day (`paid_on`) and the form from its payment, and each invoice that it pays is a line of the kind `pagado`. Payments in two currencies keep `XXX` and no amount.
- `status` is always `vigente`: nothing sets `cancelado` yet.

## The link to the ledger (`lib/cfdi_links.rb`)

A transaction names its documents in one line of metadata, `cfdi: "<uuid> <uuid>"`, in lower case. The ledger is the only place that keeps the link. Do not add a column for it.

- From a document to its transactions: `CfdiLinks.all` scans the files that rledger reads. From a transaction to its documents: `StatementRows.header` on a statement, and `ENTRY_META('cfdi')` in the journal. A UUID that the ledger has no document for shows as text.
- An invoice that is paid later (MetodoPago PPD) is linked through its payment receipt, which has the real day, amount and form. `CfdiPayments.share` gives the links in both directions, one step only. The pages read `cfdi_links`, which has them. `own_links` has only what the ledger says of the document itself, for "Quitar".
- No value of a form becomes a link. Each writer finds the UUID itself:

| Writer | Proposes with | What the form sends |
|---|---|---|
| Revisar (`app/review.rb`) | `CfdiMatch.of`: same amount, within 3 days | A ticked box. `linked_values` puts the UUID. |
| The page of a document (`app/factura_ligas.rb`) | `CfdiCandidates.of`, or the search `?buscar=` | `pick[]`: the file, the line and a digest of the transaction. The UUID is the one of the URL. |
| "Por ligar" (`app/facturas_por_ligar.rb`) | `CfdiCandidates.pairs`, for one tax year | A box that chooses among the pairs that the server finds again. |
| "Ligas que pasan a su recibo de pago", on the same page | `link_moves` | The same. The receipt takes the place of the invoice (`CfdiLinks.swap`). |

- A receipt is always matched by the day of its payment. Revisar and "Por ligar" take one up to `PAID_DAYS` (10) days away, never an invoice that has a receipt, and nothing with two matches. The page of a document is wider (`SAME_DAYS`, 35, and a tip within `NEAR_DAYS`), because there the person picks.
- A pick goes through `LedgerEdit`. A digest that no longer matches is a 409, or is left out in "Por ligar".
- One save is one commit through `App#commit`, under the ledger's lock, with one check before the writes and one after them (`LedgerEdit.checked`). A failure puts every file back (`restoring`).
- When rledger fails, the page of a document opens without candidates, and "Por ligar" is a 502.

Not built: a link from the edit dialog, pairs for a credit note, an issued invoice or an issued receipt, and the postings of the deductions of a payroll receipt.

## The pages

- `app/factura.rb` loads after `app/facturas.rb` and `app/facturas_por_ligar.rb`. Its route `/facturas/:uuid` would take their paths.
- `/facturas` adds up one tax year (`Cfdis.year`). Each figure over the tables is a sum of their totals, and purchases ("Otras facturas que recibiste") are in none. A table over 11 rows folds into "Otros" unless `todas=1`.
- Every foreign client has the RFC `XEXX010101000`, so group and link those by name.
- In a sum, a credit note (E) takes away, and a payment receipt (P) adds nothing, because its amount is in the invoice. The one exception is a list with `tipo=P`.
- `/facturas/lista`: `list_filters` passes a value to `Cfdis.list` only when it has the right shape, and every value is bound. `sin_ligar` is filtered in Ruby, because the links are in the ledger. `q` does not find the issuer's folio, which is only in the XML.
- `/facturas/<uuid>` reads the XML from the bucket each time (`CfdiDetail`). The rows keep only what the sums need: do not add columns for the page. The `document` helper is the gate of this page, of `/xml` and of `/impresa`: a UUID with a row in the current ledger, before anything reads the bucket. When the bucket fails, the page is a 502 that keeps what the row has.
- `CfdiDetail` gives values and no HTML, and `detail_value` writes them. A code that `CfdiCatalogs` lacks shows as it is.
- `reading_path` is where a link from a transaction lands: a receipt that pays one invoice of the ledger opens that invoice, at its payment.
- `/facturas/<uuid>/impresa` is a page that the browser prints. The app makes no PDF. The address in its QR code follows a third-party description of Anexo 20 and was never tried against the SAT. A retención has no QR code.
- The fixtures in `test/fixtures/cfdi` are invented. No real document goes into the repo.
