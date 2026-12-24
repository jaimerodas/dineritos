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
  - "bin/cfdi-reread"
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

A ledger keeps the tax documents of one person: the CFDI that they issued and received (invoices, payroll receipts, payment receipts) and the CFDI de retenciones that they received (interest, dividends, rent). The page shows what the documents say. It calculates no tax, and nothing here writes to the ledger repo.

The path of a document:

1. `bin/cfdi` runs on the person's laptop (see `cfdi-cli.md`). It asks the SAT's Descarga Masiva web service for the documents, with the person's e.firma, and saves the zips. The app never sees the e.firma: no code in `app/` or `lib/` reads a `.cer`, a `.key` or their password, and none must.
2. It posts each XML of the zips to `POST /api/cfdi`, with a token of the scope `cfdi`.
3. `Cfdis.store` reads the XML (`CfdiDocument.parse`), puts the file in the bucket and writes one row in `cfdis` and one row per line in `cfdi_lines`.

The service gives no PDF.

## The intake (`POST /api/cfdi`)

- Both routes start with `api_scope 'cfdi'` (see `signin.md`). A token of that scope sends documents. It reads one thing, `GET /api/cfdi`: the RFC of the ledger and the day of its latest received CFDI, issued CFDI and retención (`Cfdis.latest`), which is how `bin/cfdi` knows what to ask the SAT for.
- The body of the POST is one XML. The answers are JSON: 201 for a new document, 200 for one that the ledger has, 422 with the reason for one that it refuses, and 502 when the bucket fails. A 201 and a 200 also say what `bin/cfdi` lists of the document: its day, its kind and type, the other party and its total.
- `CfdiDocument.parse` is a trust boundary, because the XML comes from a person:
  - It refuses a body over 512 KB, and the route reads no more than that.
  - It refuses a document with a DOCTYPE before REXML sees it, so the document defines no entity.
  - The UUID of the SAT's stamp becomes the key in the bucket and a file name on disk, so it must match `CfdiDocument::UUID`. The app stores it in lower case.
  - It takes a CFDI 3.3 or 4.0 and a retención 1.0 or 2.0, by the namespace of the root.
- The app does not check the SAT's signature. A person can send a document that they made, and it shows only in their own ledger.
- `ledgers.rfc` says whose documents the ledger takes (the RFC field of `/ledger`). `Cfdis.store` refuses a document where that RFC is not the issuer or the receiver, and a ledger without an RFC refuses every document. The side that the RFC has is the `direction` of the row, so `/ledger/rfc` refuses a change while the ledger has documents.
- The bucket goes before the rows. A bucket failure leaves no row, so the next push sends the document again. B2 fails an upload now and then (a 500 `InternalError` in the first real push, after 570 documents), so `bin/cfdi` sends a document that gets a 502 up to three times before it stops. `(ledger_id, uuid)` is the primary key, so two pushes at once write one row.

## The rows (`db/7_cfdi.sql`)

- Money is an integer of millionths of the document's currency, because a retención has six decimals. `rate` is the exchange rate as text. `Cfdis.pesos` converts with BigDecimal.
- `year` is the tax year, set at the intake:
  - A payroll receipt: the year of its pay date (`FechaPago`), not of its issue. A receipt of January can pay December.
  - A retención: the year that it states (`Ejercicio`). A bank issues the document of one year in February of the next.
  - Any other document: the year of its date.
- A payroll receipt can hold two `Nomina` blocks, and the row adds them. Its lines are each percepción, deducción and otro pago. Deducción 002 is ISR and 001 is IMSS.
- The two versions of a retención name the same things differently (`RfcE` and `RFCEmisor`, `Ejercicio` and `Ejerc`). `CfdiDocument::Xml#value` takes a list of names.
- For interest, the total of a retención is not reliable: one bank puts the real interest there and another the nominal. The `Intereses` block states both, and it becomes a line (`amount` is the nominal interest, `taxed` the real one). A retención of interest without that block has only its total.
- A payment receipt (type P) states a Total of 0 and the currency `XXX`: all 192 of the real ones do. Its row takes what its payment says (`payment_fields`, from the SAT's Pagos 1.0 and 2.0): `total` is the Monto, in `currency` (MonedaP), `paid_on` is the FechaPago, and `payment_form` the FormaDePagoP. Its tax year stays the one of its date. Each invoice that it pays is a line of the kind `pagado`: `code` is the folio fiscal of the invoice and `amount` its ImpPagado, in the invoice's currency (`db/8_cfdi_pagos.sql`). Pagos 1.0 can leave ImpPagado out when the payment has one invoice: then it is the Monto. An IdDocumento that is no folio fiscal is no line. A receipt whose payments have two currencies keeps `XXX` and no amount (none of the real ones).
- A receipt stored before December 2026 has none of that. `bin/cfdi-reread` (`CfdiPayments.reread`) reads its XML from the bucket again and fills its row and its lines. A second run does nothing. Run it once after the deploy that brings `db/8` (see `operations.md`).
- `status` is `vigente` for every row. Nothing sets `cancelado` yet: the XML requests bring only valid documents, and no code reads the Metadata.
- The lines of the concepts keep the description, the SKU (`NoIdentificacion`) and the SAT's product code. No page shows them yet.

## The link to the ledger (`lib/cfdi_links.rb`, `lib/cfdi_match.rb`)

A transaction of the ledger names its tax documents in one line of metadata: `cfdi: "<uuid>"`, with the UUID in lower case. A transaction that several documents explain has their UUIDs in that one line, with a space between them (one deposit can pay two payroll receipts). The person asked for this standard in December 2026.

- The ledger is the only place that keeps the link. The database has no column for it. So a link that a person types by hand counts the same as one that Revisar writes, and a pull or a hand edit cannot leave a second store behind.
- The way back, from a document to its transactions, is a scan: `CfdiLinks.all` reads each file of `LedgerFiles.all` that has the text `cfdi:`, and gives `{ uuid => [{ file:, line:, date:, text: }] }`, the earliest transaction first, each with the line of its header and its payee and narration. Two transactions can name one document, as two payments of one invoice do. On the real ledger (166 files, no link yet) the scan takes 12 ms. The page of a document lists each transaction, with a link to that line (`/files/<file>#L<line>`). A statement file counts only when the main file includes it, as every statement that a job adds is.
- The way there, from a transaction to its documents, needs no scan. A row of a statement has the line from its file (`StatementRows.header`), and a row of the journal from rledger (`ENTRY_META('cfdi')`, see `reports.md`). `CfdiLinks.uuids` reads the value, and `_txn.erb` shows "Factura:" under the postings, with each document as the name of its other party (`invoice_links`). A UUID that the ledger has no document for is text: a person can type a link before the document comes.
- An invoice that is paid later (MetodoPago PPD) and its payment receipts are one thing for the ledger (`lib/cfdi_payments.rb`, December 2026). The receipt is the document of the transaction: it has the day that the money came, the amount and the form. The invoice says only what was bought, and its FormaPago is 99. So a `cfdi:` line names the receipt, and the invoice is in the ledger through it.
  - `CfdiPayments.share` gives the links of a ledger with that rule, in both directions: a transaction that names a receipt is one of each invoice that the receipt pays, and a transaction that names an invoice (a link from before its receipt came, or of an invoice with no receipt) is one of its receipts. The pages read these (`cfdi_links`), so the list, "Sin ligar", the states and "Por ligar" count both documents as linked. `own_links` has only what the ledger says of a document itself, for "Quitar". The sharing is one step: a second invoice of a receipt gets nothing from the first.
  - An invoice that was paid in parts has one transaction for each receipt. When the transactions name the invoice itself, each receipt shows all of them. When each names its own receipt, each is exact.
  - Measured on the real documents: 192 receipts, each with one payment, 168 of one invoice and 24 of two. They name 185 invoices. 184 of those are in the documents, and all are PPD. Of 216 PPD invoices, 154 have one receipt, 30 have two or three, and 32 have none (Telcel, and AWS invoices of 20 cents). The payment is a median of 6 days after the invoice, and up to 257.
  - For the 55 received payments since the ledger starts: the day and the amount of the receipt find one transaction for 35 within 3 days and for 49 within 7 or 10. The day and the total of the invoice find one for 28. For 3, the two rules find different transactions, so a link by the invoice's day can be wrong there.
- `CfdiMatch.of(rows)` proposes the document of a charge: a valid received invoice (type I) with the same amount and currency, dated up to 3 days from the charge, that no transaction names yet. An invoice that has a payment receipt is no candidate: its receipt is, by the day and the amount of its payment, up to 10 days from the charge (`CfdiCandidates::PAID_DAYS`), and the narration is what the invoice says. A charge with two candidates gets none, and so does a document that two rows of the statement could have paid. It looks only at the rows that it gets: a charge of the same amount in another statement is not seen.
  - Measured on the real ledger in December 2026, with every received invoice since its first statement: 219 of 544 paired with one transaction and 7 with more than one. Of the 131 from Amazon, 106 paired, 80 on the day of the invoice. The app's own matcher, on a copy of that ledger, found 216. The invoices without a pair were mostly paid by transfer, or from an account that the ledger does not have.
  - Amazon's Marketplace sellers send no invoice, so two of three Amazon charges of that ledger have none.
- A match is a proposal. Only the save of a person in Revisar makes it a link (see `revisar.md`). The form sends a ticked box, and the server writes the UUID that it matches itself (`linked_values` in `app/review.rb`): a value of the form never becomes a link.
- The page of a document writes and removes links too (`app/factura_ligas.rb`, December 2026), so a transaction that is already classified can get its document. Under the headline, a box lists each transaction that names the document, with "Quitar", and the transactions that the document can explain, to tick, with "Ligar". The box is open when the document has no link and has candidates, and after a search. The one transaction with the amount of a document without a link comes ticked.
  - `CfdiCandidates.of` gives the candidates: a posting on an Assets or a Liabilities account (`Reports.own_postings`), in the currency of the document, with its amount up to 35 days from it, or with up to a fifth more (a tip) up to 10 days from it. The same amount comes first, then the nearest day. The day of a payroll receipt is its pay date. Money leaves for a received invoice, and comes in for a payroll receipt, a refund and an issued invoice (`inflow?`).
  - Measured on the real ledger in December 2026, with 497 received invoices since its first transaction: 225 have a transaction of the same amount within 3 days, 49 more within 35 days, and 95 more have one of up to a fifth more within 10 days. A smaller amount gave three candidates for each document, so it is left to the search. 99 have no candidate. Of 53 payroll receipts, 48 have one deposit of their net within 3 days of the pay date. The query costs 40 ms there.
  - `?buscar=` replaces the candidates with the transactions of half a year around the document that have those words in the payee or the narration, whatever their amount. `Reports.bql_text` escapes the words, as for the `q` of the journal.
  - A candidate with one currency only: an invoice in dollars that a card in pesos paid gets none, and the search finds it. A retención has no one amount, so it has the search only. A payment receipt has the amount and the day of its payment.
  - The save is `POST /facturas/<uuid>/ligar` or `/desligar`, with a `pick[]` for each transaction: its file, the line of its header, and a digest of its text (`CfdiCandidates.pick`). The trust boundary: the UUID is the one of the URL, after the `document` helper. The file and the line pass `LedgerEdit`. The digest only says that the transaction still reads as the page showed it, else the answer is 409. A UUID in the form is ignored.
  - `CfdiLinks.add` puts the UUID in the `cfdi:` line that the transaction has, after a space, or in a new line under the header. `CfdiLinks.remove` takes it out, and the line with it when no UUID is left.
  - One save is one commit through `App#commit` ("Factura de X: ligada a 2025-03-11 Tienda"), under the ledger's lock. The ledger has one check before the writes and one after them, for every transaction of the save (`LedgerEdit.checked`). A failure puts every file of the save back (`restoring`), and its answer is plain text: 404, 409, 422 with the errors of the check, or 502.
  - When rledger fails, the box has no candidates and the page still opens.
- "Por ligar" (`/facturas/por-ligar`, `app/facturas_por_ligar.rb`, December 2026) links many documents in one save, for the years of transactions from before the documents came. It is the third page of the title nav, for one tax year.
  - `CfdiCandidates.pairs` gives its rows. A pair is a document without a link and the one transaction with its amount and currency, up to 3 days from it, when that transaction fits no other document of the year and names no document yet. The documents are the valid received invoices (type I), the payroll receipts, by their pay date, and the received payment receipts, by the day of their payment and up to 10 days from it (`pairable?`, `PAID_DAYS`). An invoice that has a receipt is no pair itself (`CfdiPayments.unpaid`): the row of its receipt shows what the invoice bought, and the save writes the receipt. One query (`Reports.own_postings`) gives the postings of the whole year.
  - Measured on the real ledger in December 2026: 282 pairs (187 invoices, 49 payment receipts and 46 payroll receipts). Before the receipts were pairs: 262, with 28 invoices that a receipt pays. A receipt gains nothing after 7 days: 35 pairs at 3 days, 44 at 5, 49 at 7, 10 and 15. The work of the page takes about 100 ms for a year of 380 documents.
  - Each pair is a row with a ticked box: the document, its day, the transaction with a link to its line, and the total. The person clears the boxes of the wrong pairs. Under the table, one line says how many other documents of the year have no link, with the link to the list with `sin_ligar=1`.
  - The trust boundary: the save (`POST /facturas/por-ligar`) finds the pairs again, under the ledger's lock, and writes the ones whose box came ticked (`pair_value`: the UUID and the pick). A value of the form only chooses among the pairs of the server, so no UUID, file or line of the form is written. A pair that the ledger no longer has is left out, and the page that follows shows what is left.
  - The save is the one of the page of a document: `write_links`, one check of the ledger for all, one commit ("Facturas de 2025: 141 ligadas a su transacción"), and the same plain-text answers to a failure.
  - A document of another tax year is no rival, so an invoice of December 31 and one of January 2 can each pair with the same charge, in their own years. The second save then finds that the transaction names a document, and leaves it out.
  - Under the pairs, "Ligas que pasan a su recibo de pago" lists each transaction that names an invoice which has a receipt (`link_moves`): the links from before the receipts counted. The receipt of a row is the payment of the invoice nearest to the day of the transaction. The box comes ticked when the transaction is the one that the receipt finds itself (`receipt_picks`, the rule of a pair), and not when it is another: there the day of the invoice found a charge that the receipt does not confirm. `POST /facturas/por-ligar/recibos` finds the rows again and, for each ticked one, puts the receipt in the place of the invoice in the `cfdi:` line (`CfdiLinks.swap`), in one commit ("Facturas de 2025: 3 ligas pasan a su recibo de pago"). A transaction that already names a receipt of the invoice is no row.
  - The two forms of the page have picks with the line of each transaction. A save of one form moves the lines of the file, so the page loads again before the other form is sent: a stale pick writes nothing.
  - When rledger fails, the page is a 502 that says so.
- Not built yet: a link from the side of the transaction (in the edit dialog), a pair for a credit note or an issued invoice (the real documents have 3 and 1), a pair for a receipt that the person issued, and the postings of the deductions of a payroll receipt: a link names the document and changes no amount. The tax year of a personal deduction that is paid later is the year of the invoice, not of its payment.

## The pages

- `/facturas` is one tax year, in five tables: salary by employer, retenciones by issuer and type, issued invoices by client, personal deductions (UsoCFDI D01 to D10) by use, and the other received invoices by issuer. `Cfdis.year` adds them up in Ruby from the valid rows of the year. Each row links to its documents in the list. A table with no rows does not show, with its heading: a person with a salary and no clients sees no table of clients. A year where the five are empty (payment receipts only) has one line that links to the list.
- A table of more than 11 rows shows its 10 largest and a row "Otros N renglones" that adds up the rest, so the page stays a summary and the rows still add up to the total. A person with crowdfunding has one issuer per project: 57 rows in one real year. "Otros" links to the same page with `todas=1`, which shows every row of every table and a link back. A table of 11 rows shows whole, because an "Otros" of one row would take the same room. The cap is in the `table` lambda of the view, so each table of the page has it.
- "Otras facturas que recibiste" is the last table: the received invoices (I and E) whose use is not a personal deduction, which are the purchases. They are most of the documents (2,256 of 2,446 in the real files), and before this table the year page showed none of them. They go into no figure: a purchase is not income, and the yearly return does not take it. A payment receipt is in no table.
- Over the tables, the page has the figures of the year (`Cfdis::Year#totals`, `.figures`). Each one is a sum of totals of the tables, so a person can check it against them:
  - Ingresos: the salary (taxed and exempt), the "Monto" of each retención and the issued invoices before IVA.
  - Impuestos retenidos: the ISR and the IVA that employers, banks and clients withheld. A tax that the person paid themselves is in no CFDI, so it is not here.
  - Deducciones de nómina: IMSS and the other payroll deductions. Neto: the income less the two figures before it, which is what reached the person. For a salary it is the deposits, because the total of a payroll receipt is its percepciones less its deducciones. An "otro pago" with an amount (a subsidy) would reach the person and not count here; the real documents have none.
  - Deducciones personales: the total of the table, with no legal cap. It takes nothing away from the net.
  - A figure of deductions that is zero does not show. A year where every figure is zero (purchases only) has no figures.
  - Each figure says what it adds up in its `title`. The page has no paragraph for that (the person asked to remove it in December 2026).
- Every foreign client has the RFC `XEXX010101000`, so the issued invoices group those by name, without its case and punctuation. A credit note (E) takes away, and a payment receipt (P) adds nothing.
- The year control is the `.period` of Reportes: a menu of the years that have a document, which `reports.js` submits, between an arrow to the year before and one to the year after. The arrows give the bar its height: without them the menu touches the rules of the toolbar. The views beside the title are "Año fiscal", "CFDIs" (`/facturas/lista`, "Documentos" until December 2026: the menu has a group with that name) and "Por ligar".
- `/facturas/lista` is the documents of the year, with the filters `direccion`, `tipo`, `uso`, `rfc`, `sin_ligar` and `q`. `list_filters` passes a value to `Cfdis.list` only when it has the shape of one, and `Cfdis.list` binds every value. `list_keep` gives the same filters as the URL names them (`LIST_PARAMS`), for the year menu, the form and each link that keeps them.
  - `rfc` is a party, by its whole RFC on either side (`App::RFC`). The tables of the tax year link with it. Every foreign client has one RFC, so those rows link with `q` and the name.
  - A list of one party is one level under the tax year: its first row is "‹ Año fiscal 2025", and its title is the name of the party, from its latest document of the year, or the RFC when the year has none. Each row there leads with its first concept, because every row has the same name.
  - A row shows the first concept of its document in a short form (`CfdiMatch.texts` and `.narration`), after the RFC.
  - A row whose document a transaction names has the status "en el ledger", a link to the line of the first one (`link_path`). A row without one has no status: most documents never get a link. `sin_ligar=1` leaves those rows out. That filter is in Ruby (`list_rows`), because the ledger keeps the links and the database does not.
  - A filtered list of more than one row ends with its total in pesos, when its rows are all issued or all received. A credit note takes away, and a cancelled document counts in nothing. Neither does a payment receipt, whose amount is in the invoice that it pays, unless the filter is `tipo=P`: a list of receipts adds up what was paid.
  - The total of a payment receipt in a row is what it paid.
  - `q` reads the RFC and the name of both parties, the folio fiscal and the descriptions of the concepts (`Cfdis::SEARCH`). The folio of the issuer is only in the XML, so `q` does not read it.
  - A search looks in the year of the page. When other years have results, one line under the list names each year with its count (`other_years`, one query for each year), and links to the same search there.
- `/facturas/<uuid>` is one document in full, and each row of the list links to it. It is in `app/factura.rb`, which loads after `app/facturas.rb` and `app/facturas_por_ligar.rb`: its route would take `/facturas/lista` and `/facturas/por-ligar`.
  - A link from a list carries the filters of that list (`document_path`). The page gives them back: its way back goes to that list, and its arrows go to the documents before and after it there (`neighbors`, from `list_rows` of its year). The list has the latest first, so "‹" is the next row. A link with no filters, as from the journal, has the whole year as its list. `CfdiDetail.read` makes it from the XML, which the page reads from the bucket each time it opens (`get` of `S3` and `LocalPdfs`). The rows keep only what the sums need, so the folio, the prices of the concepts, the pay period and the invoices that a payment pays are only in the XML. More columns would need a migration and a second read of every file for each new field.
  - The `document` helper is the gate of this page and of the XML route: the UUID must have the shape of one and a row in the current ledger, before anything reads the bucket. The XML then passes `CfdiDocument.root`, the same checks as at the intake, before REXML.
  - The page is for the person, not a copy of the XML (December 2026). Its title is the other party. Under it: what the document is in plain words (`document_kind`), its date (the pay date and the period of a payroll receipt, the period of a retención), the RFC of that party, and a link to the other documents of that party in the year (`party_documents`).
  - Under the headline is the box of its links (`_factura_ligas.erb`, see "The link to the ledger"). It does not print. An invoice that has payment receipts has no box: each receipt is linked on its own page. It keeps the box only when a transaction names the invoice itself, to take that link out.
  - An invoice that has payment receipts has a table "Pagos" after its sums (`_factura_pagos.erb`, `invoice_payments`): each payment with its day, its form, what it paid of this invoice, the balance after it, the transaction that names the receipt, and the receipt. A payment without a transaction says "Ligar", which goes to the receipt, or "Pasar la liga", which goes to "Por ligar", when a transaction names the invoice itself. Each row has the id `pago-<uuid>`.
  - `reading_path` is where a link from a transaction lands (`invoice_links`, and the rows of "Por ligar"): a receipt that pays one invoice of the ledger goes to that invoice, at its payment. A receipt of two invoices, or of an invoice that the ledger does not have, goes to its own page, which lists them.
  - The page of a receipt is short: its headline has the amount and "pagado el" with the day of the payment, then the box of its links, and each payment with the invoices that it pays, each a link.
  - Then its states (`document_states`): "En el ledger" with each transaction that names it, or "Sin ligar". "Deducción personal" and its name, for a received invoice with a use D01 to D10. How the person paid (FormaPago, except 99 "Por definir"). An invoice that is paid later says it through its receipts (`paid_state`): "Pagada el 2025-05-02 · Tarjeta de crédito", "Pagada en 2 pagos, el último el …", "1 pago, saldo 545.00", or "Pago diferido, sin recibo de pago". A personal deduction paid in cash says "▲ Pagada en efectivo" in its place, because the yearly return does not take it. For an invoice that is paid later, the form is the one of its receipts, on this page and in the cash of the year's table (`CfdiPayments.forms`). "Cancelada". The states come from the row, so the page has them when the XML fails.
  - Then what the document says. An invoice: its concepts without the SAT's codes and the unit, and its sums. A payroll receipt: each block of lines, and sums that end in the net, which is the deposit; its one concept ("Pago de nómina") does not show. A payment receipt: each payment. A retención: what it withheld and each block of its complement. A column that no row fills does not show.
  - "Datos fiscales" is a closed `<details>` at the end: both parties in full, the folio, the facts of the document, the facts of the worker of a payroll receipt, and any other complement of an invoice.
  - `CfdiDetail` gives values and no HTML: a String, an Integer (money), `{ uuid: }` or `[value, note]`. `detail_value` writes each one, and links a UUID only when the ledger has that document. Each section has a `kind` (`:concepts`, `:related`, `:payroll`, `:payroll_lines`, `:payment`, `:withheld`, `:other`), and the view decides by it what is fiscal.
  - A payroll receipt, a payment receipt and a retención have their own sections. Any other complement (a charity's permit, dividends, an airline's charges) is the list of its attributes, with a Spanish label when `CfdiCatalogs::LABELS` has one and the name of the XML when not. There a value with two to six decimals shows as money.
  - `CfdiCatalogs` names the codes of the SAT's catalogs (payment form, use, régimen). A code that it lacks shows as it is. The "Tipo de pago" of a retención shows its code: its catalog was not found to check the names.
  - When the bucket or the file fails, the answer is a 502 with the same page, which says so and keeps what the row has.
  - The page does not show the seals, the certificate numbers or the QR code. Its "Imprimir" goes to the printed representation. `@media print` still hides the menu and the row of links, for a person who prints this page with the browser.
- `/facturas/<uuid>/impresa` is the printed representation of one document (`app/factura_impresa.rb`, December 2026). The service of the SAT gives no PDF, so for many documents this page is the only way to paper. The browser prints it or saves it as a PDF: the app makes no PDF.
  - The `document` helper is its gate too. When the bucket or the file fails, it redirects to the page of the document, which says so.
  - The printed page of a payment receipt has no amount in words: the Total of the document itself is 0.
  - It has the document in full, which the page of the document folds or leaves out: both parties with their facts, the folio, the concepts with the SAT's codes and the unit, every section, the sums, and the total in words (`AmountWords`, for an invoice with a currency).
  - Its foot has what a printed representation needs, from `CfdiDetail#stamp`: the QR code, the numbers of the issuer's and the SAT's certificates, the date of certification, the RFC of the certifier, both seals, the original string of the SAT's stamp, and the legend "Este documento es una representación impresa de un CFDI".
  - The QR code holds the address of the SAT's check: `id` (the folio fiscal), `re` and `rr` (both RFC, escaped), `tt` (the total as the document writes it) and `fe` (the last eight characters of the issuer's seal). `rqrcode_core` gives the modules and `qr_svg` writes them as one SVG path, so the page needs no script and no image. Its side is 3 cm. A decode of the page's code with macOS gave back the address.
  - Not checked against the SAT's own text: the format of the address comes from a third-party page that cites Anexo 20, and the SAT's PDF did not answer. No real document was sent to the SAT's check. The first real document that a person prints is the test: scan its code.
  - A retención has no QR code. Its check is another service of the SAT, and the format of its address was not found. It prints with its seals and its folio fiscal.
  - The stamp of a retención 1.0 is version 1.0: its names start in lower case and it has no certifier (`Reader::SEALS`, `CHAIN`).
  - The title of the page is the RFC of the issuer and the folio (or the UUID), because the browser names the saved file with it.
  - The page says nothing of a cancelled document: nothing sets that status yet. The QR code leads to the SAT's answer.
  - Checked in Chrome's print to PDF: an invoice of two concepts takes one letter page, one of 35 breaks between rows, and a payroll receipt of two blocks takes two pages. Not checked: Safari, and paper.
- `/facturas/<uuid>/xml` redirects to the file in the bucket, for a UUID that has a row in the current ledger. On disk, the `/pdfs/*` route serves it with the type of its extension.
- The names of the catalogs (`RETENTION_TYPES`, `DEDUCTIONS`) come from the SAT's c_CveRetenc and c_UsoCFDI.
- The tables have the class `parties` (see `ui-design.md`).
- The fixtures in `test/fixtures/cfdi` are invented. No real document goes into the repo.
