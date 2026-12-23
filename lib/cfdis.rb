# frozen_string_literal: true

require 'bigdecimal'
require 'tempfile'
require 'time'

module Dineritos
  # The tax documents of a ledger: the rows of `cfdis` and `cfdi_lines`, and the XML of each
  # in the bucket (Config.cfdi_key). A ledger takes the documents of one RFC, its own
  # (`ledgers.rfc`), which is the issuer or the receiver of each one.
  #
  # The sums are in pesos, as integers of millionths. A document in another currency
  # counts at its own exchange rate. A cancelled document counts in nothing.
  module Cfdis
    # What `store` did with a document: `created` is false when the ledger had it already.
    Stored = Data.define(:uuid, :created)
    # The tables of the tax year page, each a list of hashes with symbol keys.
    Year = Data.define(:payroll, :retentions, :issued, :deductions, :others) do
      # The figures over the tables, each a sum of their totals. The income is the salary
      # (taxed and exempt), the amount of each retención (its nominal interest when it
      # states one) and the invoices before IVA. The net is what reached the person: the
      # income less the taxes withheld (ISR and IVA) and the payroll deductions (IMSS and
      # the rest). The personal deductions take nothing away here: the page calculates no tax.
      def totals
        withheld = sum(payroll + retentions + issued, :isr, :iva)
        kept = sum(payroll, :imss, :other)
        { income: income, withheld: withheld, payroll_deductions: kept, net: income - withheld - kept,
          personal: sum(deductions, :total) }
      end

      private

      def income
        sum(payroll, :taxed, :exempt) + retentions.sum { |row| row[:nominal] || row[:amount] } + sum(issued, :subtotal)
      end

      def sum(rows, *keys) = rows.sum { |row| keys.sum { |key| row[key].to_i } }
    end

    # The RFC of every foreign party and of "público en general": the name tells them apart.
    GENERIC_RFCS = %w[XEXX010101000 XAXX010101000].freeze
    # UsoCFDI D01 to D10: the personal deductions of the yearly return.
    DEDUCTION = /\AD(?:0[1-9]|10)\z/
    CASH = '01'
    # The `type` filter of `list`: the kind and the type of the documents that it takes.
    TYPES = { 'I' => %w[cfdi I], 'E' => %w[cfdi E], 'P' => %w[cfdi P], 'N' => %w[cfdi N],
              'R' => ['retencion', nil] }.freeze
    # What `query` reads: the RFC and the name of both parties, the folio fiscal, and what the
    # concepts of the document say.
    CONCEPT = 'EXISTS (SELECT 1 FROM cfdi_lines WHERE cfdi_lines.ledger_id = cfdis.ledger_id ' \
              "AND cfdi_lines.uuid = cfdis.uuid AND kind = 'concepto' AND description LIKE ? ESCAPE '\\')"
    SEARCH = "(#{[*%w[issuer_rfc issuer_name receiver_rfc receiver_name uuid].map do |column|
      "#{column} LIKE ? ESCAPE '\\'"
    end, CONCEPT].join(' OR ')})".freeze

    class << self
      # Reads the XML, puts it in the bucket (`pdfs`: an S3 or a LocalPdfs) and writes its
      # rows. The same document a second time changes nothing. CfdiDocument::Invalid when
      # the XML is not a document, or is not of the RFC of the current ledger.
      def store(xml, pdfs:)
        document = CfdiDocument.parse(xml)
        row = row_of(document)
        return Stored.new(document.uuid, false) if find(row[:ledger_id], document.uuid)

        put(pdfs, Config.cfdi_key(document.uuid), xml)
        Stored.new(document.uuid, insert(row, document.lines))
      end

      def find(ledger_id, uuid) = DB.first('SELECT * FROM cfdis WHERE ledger_id = ? AND uuid = ?', ledger_id, uuid.to_s)

      # The tax years that have a document, the latest first.
      def years(ledger_id)
        DB.execute('SELECT DISTINCT year FROM cfdis WHERE ledger_id = ? ORDER BY year DESC', ledger_id)
          .map { |row| row['year'] }
      end

      # The day of the latest document of each request that bin/cfdi presents to the SAT: the
      # received and the issued CFDI, and the retenciones. nil for one with no document.
      def latest(ledger_id)
        rows = DB.execute('SELECT kind, direction, MAX(issued_at) AS day FROM cfdis WHERE ledger_id = ? ' \
                          'GROUP BY kind, direction', ledger_id)
        days = rows.to_h { |row| [row.values_at('kind', 'direction'), row['day'][0, 10]] }
        { recibidos: days[%w[cfdi recibido]], emitidos: days[%w[cfdi emitido]],
          retenciones: days[%w[retencion recibido]] }
      end

      # The documents of one tax year, the latest first. The filters: `direction`, `type` (a
      # key of TYPES), `use` (a UsoCFDI), `party` (the RFC of either party, whole) and `query`
      # (a part of what SEARCH reads). Any other key is ignored.
      def list(ledger_id, year, filters = {})
        kind, code = TYPES[filters[:type]]
        query = like(filters[:query])
        where = { 'ledger_id = ?' => ledger_id, 'year = ?' => year, 'direction = ?' => filters[:direction],
                  'kind = ?' => kind, 'type = ?' => code, 'use = ?' => filters[:use],
                  '? IN (issuer_rfc, receiver_rfc)' => filters[:party],
                  SEARCH => query && ([query] * SEARCH.count('?')) }.compact
        DB.execute("SELECT * FROM cfdis WHERE #{where.keys.join(' AND ')} ORDER BY issued_at DESC, uuid",
                   *where.values.flatten)
      end

      # The four tables of one tax year, from its valid documents.
      def year(ledger_id, year)
        valid = "ledger_id = ? AND year = ? AND status = 'vigente'"
        docs = CfdiPayments.forms(ledger_id, DB.execute("SELECT * FROM cfdis WHERE #{valid}", ledger_id, year))
        lines = DB.execute('SELECT cfdi_lines.* FROM cfdi_lines JOIN cfdis USING (ledger_id, uuid) ' \
                           "WHERE #{valid} AND cfdi_lines.kind != 'concepto'", ledger_id, year)
        TaxYear.new(lines.group_by { |line| line['uuid'] }).tables(docs)
      end

      # The amount of a document in pesos. A payment receipt of two currencies has the currency
      # XXX and no amounts.
      def pesos(doc, column)
        amount = doc[column].to_i
        %w[MXN XXX].include?(doc['currency']) ? amount : (amount * BigDecimal(doc['rate'])).round
      end

      private

      # `text` as a part of a LIKE, with its own % and _ escaped. nil for no text.
      def like(text) = text && "%#{text.to_s.gsub(/[\\%_]/) { |char| "\\#{char}" }}%"

      def row_of(document)
        document.fields.merge(ledger_id: Ledger.current.id, direction: direction(document.fields),
                              created_at: Time.now.utc.iso8601)
      end

      def direction(fields)
        rfc = Ledger.current.rfc or raise CfdiDocument::Invalid, 'Falta el RFC del ledger: ponlo en Configuración'
        return 'emitido' if fields[:issuer_rfc] == rfc
        return 'recibido' if fields[:receiver_rfc] == rfc

        raise CfdiDocument::Invalid,
              "El documento no es de #{rfc}: lo emitió #{fields[:issuer_rfc]} para #{fields[:receiver_rfc]}"
      end

      def put(pdfs, key, xml)
        Tempfile.create(['cfdi', '.xml'], binmode: true) do |file|
          file.write(xml)
          file.close
          pdfs.put(key, file.path, content_type: 'application/xml')
        end
      end

      # False when another request wrote the same document after `store` looked.
      def insert(fields, lines)
        DB.transaction do
          next false if find(fields[:ledger_id], fields[:uuid])

          insert_row('cfdis', fields)
          lines.each { |line| insert_row('cfdi_lines', line.merge(fields.slice(:ledger_id, :uuid))) }
          true
        end
      end

      # The column names are the keys that CfdiDocument and `store` write, never a caller's.
      def insert_row(table, row)
        DB.execute("INSERT INTO #{table} (#{row.keys.join(', ')}) VALUES (#{(['?'] * row.size).join(', ')})",
                   *row.values)
      end
    end

    # The tables of one tax year. `lines` are the rows of cfdi_lines by the UUID of their
    # document. Each table maps its keys to the column that it adds up.
    class TaxYear
      PAYROLL = { taxed: 'taxed', exempt: 'exempt', isr: 'isr_withheld', net: 'total' }.freeze
      RETENTION = { amount: 'total', isr: 'isr_withheld', iva: 'iva_withheld' }.freeze
      ISSUED = { subtotal: 'subtotal', discount: 'discount', tax: 'tax', isr: 'isr_withheld', iva: 'iva_withheld',
                 total: 'total' }.freeze

      def initialize(lines)
        @lines = lines
      end

      def tables(docs)
        received, issued = docs.partition { |doc| doc['direction'] == 'recibido' }
        invoices, retentions = received.partition { |doc| doc['kind'] == 'cfdi' }
        Year.new(payroll: payroll(invoices.select { |doc| doc['type'] == 'N' }), retentions: retentions(retentions),
                 issued: issued(issued), deductions: deductions(invoices), others: others(invoices))
      end

      private

      # One row per group that `key` gives, with the party of its latest document.
      def grouped(docs, party, key = ->(doc) { doc["#{party}_rfc"] })
        docs.group_by(&key).map do |_, group|
          rfc, name = group.max_by { |doc| doc['issued_at'] }.values_at("#{party}_rfc", "#{party}_name")
          yield(group).merge(rfc: rfc, name: name || rfc, count: group.size)
        end
      end

      def sum(docs, column) = docs.sum { |doc| Cfdis.pesos(doc, column) }
      def sums(docs, columns) = columns.transform_values { |column| sum(docs, column) }

      # The lines of `docs` of one kind, added up: all of them, or those that the block takes.
      def lines_sum(docs, kind, column = 'amount')
        docs.flat_map { |doc| @lines.fetch(doc['uuid'], []) }
            .sum { |line| line['kind'] == kind && (!block_given? || yield(line)) ? line[column].to_i : 0 }
      end

      # Salary by employer. ISR is deduction 002 and IMSS is 001; the rest are other deductions.
      def payroll(docs)
        rows = grouped(docs, 'issuer') do |group|
          sums(group, PAYROLL).merge(imss: lines_sum(group, 'deduccion') { |line| line['code'] == '001' },
                                     other: lines_sum(group, 'deduccion') { |line| %w[001 002].none?(line['code']) })
        end
        rows.sort_by { |row| -row[:taxed] }
      end

      # By issuer and type of retención.
      def retentions(docs)
        rows = grouped(docs, 'issuer', ->(doc) { doc.values_at('issuer_rfc', 'type') }) do |group|
          sums(group, RETENTION).merge(type: group.first['type'], loss: lines_sum(group, 'perdida'),
                                       **interest(group))
        end
        rows.sort_by { |row| [-(row[:nominal] || row[:amount]), row[:rfc], row[:type]] }
      end

      # nil when no document of the group states its interest.
      def interest(group)
        stated = group.any? { |doc| @lines.fetch(doc['uuid'], []).any? { |line| line['kind'] == 'interes' } }
        { nominal: (lines_sum(group, 'interes') if stated), real: (lines_sum(group, 'interes', 'taxed') if stated) }
      end

      # The invoices that the person issued, by client. A credit note (E) takes away, and a
      # payment receipt (P) adds nothing.
      def issued(docs)
        invoices = docs.select { |doc| doc['kind'] == 'cfdi' && %w[I E].include?(doc['type']) }
        grouped(invoices, 'receiver', method(:client)) { |group| net(group) }.sort_by { |row| -row[:total] }
      end

      # The rest of the received invoices, by issuer: the purchases, which are in no figure.
      def others(docs)
        rest = docs.select { |doc| %w[I E].include?(doc['type']) && !DEDUCTION.match?(doc['use']) }
        grouped(rest, 'issuer') { |group| net(group) }.sort_by { |row| [-row[:total], row[:rfc]] }
      end

      def net(group)
        credits, charges = group.partition { |doc| doc['type'] == 'E' }
        net = ISSUED.transform_values { |column| sum(charges, column) - sum(credits, column) }
        net.except(:discount).merge(subtotal: net[:subtotal] - net[:discount])
      end

      # Every foreign client has the same RFC, so the name tells those apart, without its
      # case and punctuation.
      def client(doc)
        rfc = doc['receiver_rfc']
        GENERIC_RFCS.include?(rfc) ? [rfc, doc['receiver_name'].to_s.upcase.gsub(/[^[:alnum:]]/, '')] : rfc
      end

      # The received invoices whose use is a personal deduction, by use. `cash` is the part
      # paid in cash, which the yearly return does not take.
      def deductions(docs)
        personal = docs.select { |doc| doc['type'] == 'I' && DEDUCTION.match?(doc['use']) }
        personal.group_by { |doc| doc['use'] }.sort.map do |use, group|
          cash = group.select { |doc| doc['payment_form'] == CASH }
          { use: use, count: group.size, total: sum(group, 'total'), cash: sum(cash, 'total') }
        end
      end
    end
  end
end
