# frozen_string_literal: true

module Dineritos
  # One transaction as a row (_txn.erb), the same in the journal and on a statement. Reopens App.
  class App
    # What a row may leave out.
    TXN = { statement: nil, fold: true, err: nil, tail: nil, original: nil, fixme: false, rule: nil,
            running: nil, cfdi: nil }.freeze

    helpers do
      def txn(row) = erb(:_txn, layout: false, locals: TXN.merge(row))

      # ` class="debit"` for money out and ` class="credit"` for money in. Nothing for zero. HTML.
      def side(amount) = { -1 => ' class="debit"', 1 => ' class="credit"' }[amount <=> 0]

      # The words of a row. `original` is the bank's description, which exists apart from the
      # narration only after a rule or an edit replaced it: then it goes under the postings.
      # A narration that is still the bank's (`raw`) shows whole, with its RFC and /REF part muted.
      def row_text(narration, original, raw:)
        return { text: narration, original: original } if original
        return { text: narration } unless raw

        text, tail = split_description(narration)
        { text: text, tail: tail }
      end

      def fixme?(accounts) = accounts.include?(BeancountDetailer::FIXME)

      # Who a tax document is from, for the person: its client when they issued it, else its issuer.
      def other_party(row)
        side = row['direction'] == 'emitido' ? 'receiver' : 'issuer'
        row["#{side}_name"] || row["#{side}_rfc"]
      end

      # The tax documents that a transaction names in its `cfdi:` line (CfdiLinks), each as a
      # link with the name of its other party. A payment receipt of one invoice goes to that
      # invoice, at its payment (`reading_path`). A UUID that the ledger has no document for
      # is text. HTML, or nil for a transaction that names none.
      def invoice_links(cfdi)
        links = CfdiLinks.uuids(cfdi).map do |uuid|
          row = Cfdis.find(Ledger.current.id, uuid)
          row ? %(<a href="#{h(ledger_path(reading_path(row)))}">#{h(other_party(row))}</a>) : h(uuid)
        end
        "Factura: #{links.join(', ')}" unless links.empty?
      end
    end

    helpers do
      # A transaction of the journal: the amount is the sum of the matched postings, and each
      # account links to its journal. Only a row of a statement file has the bank's narration.
      def journal_txn(txn, period)
        link = journal_statement_link(txn[:file])
        txn.slice(:date, :file, :line, :flag, :payee, :sum, :running, :cfdi).merge(
          row_text(txn[:narration], txn[:original], raw: !link.nil?), journal_postings(txn[:postings], period),
          statement: link && ledger_path(link), err: row_error(txn[:file], txn[:line])
        )
      end

      def journal_postings(postings, period)
        { fixme: fixme?(postings.map { |p| p[:account] }), postings: postings.map { |p| journal_posting(p, period) } }
      end

      def journal_posting(posting, period)
        currency, number = posting[:amount].first
        { html: account_links(posting[:account], period), amount: number, currency: currency,
          klass: ('matched' if posting[:matched]) }
      end
    end

    helpers do
      # A movement of a statement. It does not fold: the headline has the amount, and under it is
      # where the money went. Only the bank's description folds, behind the headline. `rule` is
      # the action and the `back` of "Hacer regla", for a row with no account yet.
      def statement_txn(row, file, rule)
        fixme = fixme?(row[:accounts])
        row.slice(:date, :line, :flag, :payee, :cfdi).merge(
          row_text(row[:narration] || row[:description], (row[:description] if row[:narration]), raw: true),
          file: file, fold: false, fixme: fixme, sum: { row[:currency] => row[:amount] }.compact,
          rule: (row.slice(:description, :amount).merge(rule) if fixme), postings: statement_postings(row)
        )
      end

      # The source has a line only when the page does not name it (`StatementRows.named`), and no
      # amount, because the headline has it. So the one account of a row has none either, unless
      # its number is another one, as in another currency.
      def statement_postings(row)
        others = row[:postings].map { |p| p.slice(:amount, :currency).merge(html: account_name(p[:account])) }
        others.first.delete(:amount) if others.one? && whole?(row, others.first)
        [({ html: account_name(row[:source]), klass: 'source' } if row[:source]), *others].compact
      end

      # A posting that takes the whole row: its number is the headline's with the other sign.
      def whole?(row, posting) = posting.values_at(:amount, :currency) == [row[:amount]&.-@, row[:currency]]

      # An account that is no link: escaped, and a long name may wrap after a colon, as in the journal. HTML.
      def account_name(account) = h(account).gsub(':', ':<wbr>')
    end
  end
end
