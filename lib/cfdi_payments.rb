# frozen_string_literal: true

module Dineritos
  # The payment receipts of a ledger (a CFDI of type P) and the invoices that they pay.
  #
  # An invoice that is paid later (MetodoPago PPD) says nothing of its payment: its FormaPago
  # is 99. The receipt says it (the SAT's Pagos 1.0 and 2.0): the day that the money came
  # (FechaPago), the amount (Monto), the form, and each invoice with what it got (ImpPagado).
  # So the receipt is the document of the transaction of the ledger, and a `cfdi:` line names
  # it. The invoice is in the ledger through its receipts.
  #
  # Measured on the real documents in December 2026: 192 receipts, each with one payment,
  # 168 of one invoice and 24 of two. Of 216 PPD invoices, 154 have one receipt, 30 have two
  # or three, and 32 have none. One receipt pays an invoice that the SAT did not give.
  module CfdiPayments
    module_function

    # Each invoice that a valid payment receipt of the ledger pays, the earliest payment
    # first: the `uuid` of the receipt with its `paid_on`, `payment_form`, `total` and
    # `currency`, the folio fiscal of the `invoice`, and the `amount` that it got, in the
    # invoice's currency. The ledger may not have the invoice.
    def all(ledger_id)
      DB.execute(<<~SQL, ledger_id)
        SELECT cfdis.uuid, cfdis.paid_on, cfdis.payment_form, cfdis.total, cfdis.currency,
               cfdi_lines.code AS invoice, cfdi_lines.amount
        FROM cfdi_lines JOIN cfdis USING (ledger_id, uuid)
        WHERE cfdi_lines.ledger_id = ? AND cfdi_lines.kind = 'pagado' AND cfdis.status = 'vigente'
        ORDER BY cfdis.paid_on, cfdis.uuid, cfdi_lines.position
      SQL
    end

    # `docs` with the form of its last payment in each invoice that a receipt pays. Such an
    # invoice states no form itself (99), and the cash of the personal deductions needs it.
    def forms(ledger_id, docs)
      forms = all(ledger_id).to_h { |payment| payment.values_at('invoice', 'payment_form') }
      docs.map { |doc| forms.key?(doc['uuid']) ? doc.merge('payment_form' => forms[doc['uuid']]) : doc }
    end

    # `links` (CfdiLinks.all) with the links that an invoice and its receipts share: a
    # transaction that names a receipt is one of each invoice that the receipt pays, and a
    # transaction that names an invoice (a link from before the receipt came) is one of its
    # receipts. One step only: a second invoice of that receipt gets nothing from the first.
    # ponytail: a receipt of an invoice that was paid in parts gets every transaction that
    # names the invoice itself. Tell them apart by the amount if a person has such links.
    def share(links, payments)
      payments.each_with_object(links.dup) do |payment, shared|
        receipt, invoice = payment.values_at('uuid', 'invoice')
        shared[invoice] = merge(shared[invoice], links[receipt]) if links.key?(receipt)
        shared[receipt] = merge(shared[receipt], links[invoice]) if links.key?(invoice)
      end
    end

    # The documents of `rows` that no receipt of `payments` pays. In "Por ligar" an invoice
    # with a receipt is no pair itself: its receipt is.
    def unpaid(rows, payments)
      paid = payments.map { |payment| payment['invoice'] }
      rows.reject { |row| paid.include?(row['uuid']) }
    end

    # How many of `rows` are in no pair of `pairs`, and are no invoice of a receipt that is.
    def left(rows, pairs, payments)
      paired = pairs.map { |row, _| row['uuid'] }
      paired += payments.select { |payment| paired.include?(payment['uuid']) }.map { |payment| payment['invoice'] }
      rows.count { |row| !paired.include?(row['uuid']) }
    end

    # The payment of `receipts` (rows of `all`) nearest to `day`. nil when none says its day.
    def nearest(receipts, day)
      receipts.select { |receipt| receipt['paid_on'] }
              .min_by { |receipt| (Date.iso8601(receipt['paid_on']) - Date.iso8601(day.to_s)).abs }
    end

    def merge(own, more) = (own.to_a | more).sort_by { |link| link.values_at(:date, :file, :line).map(&:to_s) }

    # Fills, from its XML in the bucket, each payment receipt that the ledger stored before a
    # row kept what its payment says (bin/cfdi-reread). Returns how many. A second run finds
    # nothing to do. The current ledger must be `ledger_id`, for the keys of the bucket.
    def reread(ledger_id, pdfs:)
      old = DB.execute("SELECT uuid FROM cfdis WHERE ledger_id = ? AND kind = 'cfdi' AND type = 'P' " \
                       'AND paid_on IS NULL', ledger_id)
      old.count do |row|
        document = CfdiDocument.parse(pdfs.get(Config.cfdi_key(row['uuid'])))
        DB.transaction { fill([ledger_id, row['uuid']], document) }
      end
    end

    def fill(key, document)
      fields = document.fields.slice(:total, :currency, :rate, :paid_on, :payment_form)
      DB.execute("UPDATE cfdis SET #{fields.keys.map { |name| "#{name} = ?" }.join(', ')} " \
                 'WHERE ledger_id = ? AND uuid = ?', *fields.values, *key)
      DB.execute("DELETE FROM cfdi_lines WHERE ledger_id = ? AND uuid = ? AND kind = 'pagado'", *key)
      document.lines.select { |line| line[:kind] == 'pagado' }.each do |line|
        DB.execute('INSERT INTO cfdi_lines (ledger_id, uuid, position, kind, code, amount) VALUES (?, ?, ?, ?, ?, ?)',
                   *key, *line.values_at(:position, :kind, :code, :amount))
      end
    end
  end
end
