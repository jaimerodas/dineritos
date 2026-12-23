# frozen_string_literal: true

require 'date'

module Dineritos
  # The tax document that a charge of a statement most likely paid: a received invoice of
  # the ledger with the same amount and currency, dated up to DAYS days from the charge,
  # that no transaction of the ledger names yet (CfdiLinks). An invoice that is paid later
  # has a payment receipt: then the receipt is the candidate, by the day and the amount of
  # its payment, up to CfdiCandidates::PAID_DAYS days from the charge (CfdiPayments).
  #
  # Measured on the real ledger in December 2026, with every received invoice since its
  # first statement: 219 of 544 paired with one transaction and 7 with more than one. Of
  # the 131 from Amazon, 106 paired, 80 on the day of the invoice and all within 3 days.
  # The rest have no charge of that amount: a transfer, or an account that is not here.
  #
  # A match is a proposal. Revisar shows it, and the save of a person makes it a link.
  module CfdiMatch
    DAYS = 3
    NARRATION = 80
    # `text` is what the document says was bought, and `narration` a short form of it.
    Match = Data.define(:uuid, :issuer, :text, :narration)

    module_function

    # { line => Match } for `rows` (StatementRows). A row with two candidates gets none, and
    # so does a document that two rows could have paid.
    # ponytail: "one" is one within these rows. A charge of the same amount in another
    # statement of those days is not seen; scan the ledger if a wrong link shows up.
    def of(rows)
      charges = rows.select { |row| row[:amount]&.negative? }
      return {} if charges.empty?

      payments = CfdiPayments.all(Ledger.current.id)
      matched(single(pairs(charges, unlinked(candidates(charges), payments))), payments)
    end

    def matched(pairs, payments)
      said = said(pairs.map(&:last), payments)
      pairs.to_h { |row, doc| [row[:line], match(doc, said.fetch(doc['uuid'], []))] }
    end

    # { uuid => the descriptions of what was bought }. A receipt says "Pago": what was bought
    # is in the first invoice that it pays.
    def said(docs, payments)
      bought = payments.reverse_each.to_h { |payment| payment.values_at('uuid', 'invoice') }
      texts = texts(docs.map { |doc| bought.fetch(doc['uuid'], doc['uuid']) })
      docs.to_h { |doc| [doc['uuid'], texts.fetch(bought.fetch(doc['uuid'], doc['uuid']), [])] }
    end

    def pairs(charges, invoices)
      charges.flat_map { |row| invoices.select { |doc| pays?(doc, row) }.map { |doc| [row, doc] } }
    end

    def single(pairs)
      rows = pairs.map { |row, _| row[:line] }.tally
      docs = pairs.map { |_, doc| doc['uuid'] }.tally
      pairs.select { |row, doc| rows[row[:line]] == 1 && docs[doc['uuid']] == 1 }
    end

    def pays?(doc, row)
      days = doc['type'] == 'P' ? CfdiCandidates::PAID_DAYS : DAYS
      doc['currency'] == row[:currency] && doc['total'] == (row[:amount].abs * 1_000_000).to_i &&
        (CfdiCandidates.day(doc) - Date.iso8601(row[:date])).abs <= days
    end

    # The valid invoices and payment receipts that the ledger received around the dates of
    # the rows. The day of a receipt is the day of its payment.
    def candidates(rows)
      dates = rows.map { |row| Date.iso8601(row[:date]) }
      days = CfdiCandidates::PAID_DAYS
      DB.execute(<<~SQL, Ledger.current.id, (dates.min - days).iso8601, (dates.max + days + 1).iso8601)
        SELECT uuid, type, issuer_rfc, issuer_name, issued_at, paid_on, total, currency FROM cfdis
        WHERE ledger_id = ? AND direction = 'recibido' AND kind = 'cfdi' AND type IN ('I', 'P')
          AND status = 'vigente' AND COALESCE(paid_on, issued_at) >= ? AND COALESCE(paid_on, issued_at) < ?
      SQL
    end

    # Without the documents that a transaction of the ledger already names, itself or through
    # its receipt or its invoice, and without the invoices that a receipt pays.
    def unlinked(docs, payments)
      linked = CfdiPayments.share(CfdiLinks.all, payments)
      CfdiPayments.unpaid(docs, payments).reject { |doc| linked.key?(doc['uuid']) }
    end

    # { uuid => the descriptions of its concepts }
    def texts(uuids)
      return {} if uuids.empty?

      lines = DB.execute(<<~SQL, Ledger.current.id, *uuids)
        SELECT uuid, description FROM cfdi_lines
        WHERE ledger_id = ? AND kind = 'concepto' AND uuid IN (#{uuids.map { '?' }.join(', ')}) ORDER BY position
      SQL
      lines.group_by { |line| line['uuid'] }
           .transform_values { |group| group.filter_map { |line| line['description'] } }
    end

    def match(doc, descriptions)
      Match.new(uuid: doc['uuid'], issuer: doc['issuer_name'] || doc['issuer_rfc'], text: descriptions.join('; '),
                narration: narration(descriptions))
    end

    # The first concept, cut at a word, and how many more the document has.
    def narration(descriptions)
      first = descriptions.first.to_s.gsub(/\s+/, ' ').strip
      first = "#{first[0, NARRATION].sub(/\s+\S*\z/, '')}…" if first.size > NARRATION
      descriptions.size > 1 ? "#{first} y #{descriptions.size - 1} más" : first
    end
  end
end
