-- A payment receipt (a cfdi of type P) pays invoices of the kind PPD. Its row takes what its
-- payment says: `total` is what was paid, in `currency`, `paid_on` the day that the money
-- came, and `payment_form` how. Each invoice that it pays is a line of cfdi_lines:
--   pagado       an invoice that a payment receipt pays: code is its folio fiscal, in lower
--                case, and amount what the payment paid of it, in the invoice's currency
CREATE INDEX cfdi_lines_pagado ON cfdi_lines (ledger_id, code) WHERE kind = 'pagado';
