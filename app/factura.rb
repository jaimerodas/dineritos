# frozen_string_literal: true

module Dineritos
  # The page of one tax document, /facturas/<uuid>, and its XML. Reopens App, after
  # app/facturas.rb: /facturas/lista is a route of that file, and it must match first.
  class App
    # What a document is, in plain words, by its type: issued, then received.
    DOCUMENT_KINDS = { 'I' => ['Factura emitida', 'Factura recibida'],
                       'E' => ['Nota de crédito emitida', 'Nota de crédito recibida'],
                       'P' => ['Recibo de pago emitido', 'Recibo de pago recibido'],
                       'N' => ['Recibo de nómina emitido', 'Recibo de nómina'],
                       'T' => ['Traslado emitido', 'Traslado recibido'] }.freeze
    UNDEFINED_FORM = '99' # FormaPago "Por definir": it says nothing of how the person paid

    # One document in full, read from its XML in the bucket (CfdiDetail). When the bucket or
    # the file fails, the page says so and keeps what the row has.
    get '/facturas/:uuid' do
      row = document
      locals = { row: row, links: cfdi_links.fetch(row['uuid'], []), around: neighbors(row) }
      erb :factura, locals: locals.merge(detail: CfdiDetail.read(self.class.s3.get(Config.cfdi_key(row['uuid']))))
    rescue S3::Error, CfdiDocument::Invalid
      status 502
      erb :factura, locals: locals.merge(detail: nil)
    end

    # The XML as the SAT gave it: a signed URL of the bucket, or the app's own /pdfs route.
    get '/facturas/:uuid/xml' do
      redirect self.class.s3.presigned_url(Config.cfdi_key(document['uuid'])), 302
    end

    helpers do
      # The row of the document of the URL, which must be one of the current ledger. Nothing
      # reads the bucket before this.
      def document
        uuid = params[:uuid].to_s.downcase
        (uuid.match?(CfdiDocument::UUID) && Cfdis.find(Ledger.current.id, uuid)) || halt(404, 'No hay esa factura')
      end

      # { earlier:, later: }: the documents before and after `row` in the list that the person
      # came from, which is the list of its year with the filters of the URL. The list has the
      # latest first. Nothing for a document that the list does not have.
      def neighbors(row)
        rows = list_rows(row['year'])
        index = rows.index { |other| other['uuid'] == row['uuid'] } or return {}
        { earlier: rows[index + 1], later: (rows[index - 1] if index.positive?) }
      end
    end

    # The headline of the page: what the document is, the other documents of its party, and its states.
    helpers do
      def document_kind(row)
        return "Constancia de retenciones: #{document_type(row)}" if row['kind'] == 'retencion'

        DOCUMENT_KINDS.fetch(row['type'], [row['type']] * 2)[row['direction'] == 'emitido' ? 0 : 1]
      end

      # The documents of the party of `row` in its year: how many, and the path of their list.
      # Every foreign client has one RFC, so those go by name.
      def party_documents(row)
        rfc = row[row['direction'] == 'emitido' ? 'receiver_rfc' : 'issuer_rfc']
        name = other_party(row) if Cfdis::GENERIC_RFCS.include?(rfc)
        [Cfdis.list(Ledger.current.id, row['year'], **(name ? { query: name } : { party: rfc })).size,
         list_path(row['year'], **(name ? { q: name } : { rfc: rfc }))]
      end

      # What the person asks of a document, each as HTML: is it in the ledger (`links`, of
      # CfdiLinks), is it a personal deduction, how was it paid (`payment_state`), is it
      # cancelled. `paid` are the payments of an invoice that is paid later.
      def document_states(row, links, paid = [])
        deduction = row.values_at('direction', 'type') == %w[recibido I] && row['use'].to_s.match?(Cfdis::DEDUCTION)
        [ledger_state(links), (h("Deducción personal: #{DEDUCTIONS.fetch(row['use'], row['use'])}") if deduction),
         payment_state(row, paid, deduction),
         ('<span class="status blocked">Cancelada</span>' if row['status'] == 'cancelado')].compact
      end

      def ledger_state(links)
        return 'Sin ligar' if links.empty?

        lines = links.map { |link| %(<a href="#{h(link_path(link))}">#{h("#{link[:date]} #{link[:text]}".strip)}</a>) }
        %(<span class="status ok">En el ledger</span> #{lines.join(', ')})
      end
    end

    helpers do
      # How the person paid. nil for a document that states no form: a retención, a payment receipt.
      def payment_form(row)
        form = CfdiCatalogs::FORMS[row['payment_form']]
        h(form) if form && row['payment_form'] != UNDEFINED_FORM
      end

      # A value of CfdiDetail as HTML: money, a link to another document of the ledger, a
      # value with a note under it, or text.
      def detail_value(value)
        case value
        when Integer then pesos(value)
        when Array then "#{detail_value(value.first)}<span class=\"note\">#{h(value.last)}</span>"
        when Hash then document_link(value[:uuid].to_s.downcase)
        else h(value)
        end
      end

      def document_link(uuid)
        return h(uuid) unless uuid.match?(CfdiDocument::UUID) && Cfdis.find(Ledger.current.id, uuid)

        %(<a href="#{h(ledger_path("/facturas/#{uuid}"))}">#{h(uuid)}</a>)
      end
    end

    # The parts of a CfdiDetail as HTML, for the page of a document and for its printed representation.
    helpers do
      # A list of label and value.
      def detail_facts(pairs, kind = nil)
        return '' if pairs.empty?

        items = pairs.map { |label, value| "<div><dt>#{h(label)}</dt><dd>#{detail_value(value)}</dd></div>" }
        %(<dl class="facts#{" #{kind}" if kind}">#{items.join}</dl>)
      end

      # A table. A column with no value in any row does not show.
      def detail_table(heads, rows)
        shown = (1...heads.size).select { |i| rows.any? { |row| row[i] } }
        head = shown.map { |i| %(<th class="amount">#{h(heads[i])}</th>) }
        body = rows.map { |cells| detail_row(heads, cells, shown) }
        %(<div class="table-wrap"><table class="parties"><thead><tr><th>#{h(heads[0])}</th>#{head.join}</tr></thead>) +
          "<tbody>#{body.join}</tbody></table></div>"
      end

      def detail_row(heads, cells, shown)
        rest = shown.map { |i| %(<td class="amount" data-label="#{h(heads[i])}">#{detail_value(cells[i])}</td>) }
        %(<tr><th scope="row">#{detail_value(cells[0])}</th>#{rest.join}</tr>)
      end

      def detail_section(part)
        "#{detail_facts(part[:facts], 'wide')}#{detail_table(part[:heads], part[:rows]) unless part[:rows].empty?}"
      end
    end
  end
end
