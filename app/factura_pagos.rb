# frozen_string_literal: true

module Dineritos
  # The payments of an invoice that is paid later (PPD), on its page: what its payment
  # receipts say (CfdiPayments). Reopens App.
  class App
    helpers do
      # CfdiPayments.all, read once for the request.
      def payments = @payments ||= CfdiPayments.all(Ledger.current.id)

      # { the UUID of a receipt => the UUIDs of the invoices that it pays }
      def paid_invoices
        @paid_invoices ||= payments.group_by { |payment| payment['uuid'] }
                                   .transform_values { |list| list.map { |payment| payment['invoice'] } }
      end

      # The payments of the invoice `row`, the earliest first: each row of CfdiPayments.all
      # with `left`, the balance after it.
      def invoice_payments(row)
        left = row['total']
        payments.select { |payment| payment['invoice'] == row['uuid'] }
                .map { |payment| payment.merge('left' => (left -= payment['amount'])) }
      end
    end

    helpers do
      # How the person paid, as HTML: a personal deduction (`deduction`) paid in cash needs a
      # look, because the yearly return does not take it. An invoice that is paid later says
      # it through its payments (`paid`).
      def payment_state(row, paid, deduction)
        cash = deduction && [row, *paid].any? { |doc| doc['payment_form'] == Cfdis::CASH }
        return '<span class="status missing">Pagada en efectivo</span>' if cash

        paid_state(row, paid) || payment_form(row)
      end

      # nil for a document that is not paid later: it states its own form.
      def paid_state(row, paid)
        return unless row['payment_method'] == 'PPD'
        return 'Pago diferido, sin recibo de pago' if paid.empty?

        last = paid.last
        [paid_summary(paid, last), CfdiCatalogs::FORMS[last['payment_form']]].compact.map { |text| h(text) }.join(' · ')
      end

      def paid_summary(paid, last)
        count = paid.one? ? '1 pago' : "#{paid.size} pagos"
        return "#{count}, saldo #{pesos(last['left'])}" if last['left'].positive?

        paid.one? ? "Pagada el #{last['paid_on']}" : "Pagada en #{count}, el último el #{last['paid_on']}"
      end

      # The page where a person reads a document: a payment receipt that pays one invoice of
      # the ledger is read in that invoice, at its payment. Any other document has its own.
      def reading_path(row)
        invoices = paid_invoices.fetch(row['uuid'], [])
        invoice = invoices.first if invoices.one?
        return "/facturas/#{row['uuid']}" unless invoice && Cfdis.find(Ledger.current.id, invoice)

        "/facturas/#{invoice}#pago-#{row['uuid']}"
      end
    end
  end
end
