# frozen_string_literal: true

require 'uri'

module Dineritos
  # What the page of one tax document shows, read from its XML when the page opens. The
  # rows of `cfdis` keep only what the sums of the year need, and the XML has the rest:
  # the folio, the concepts with their prices, the pay period, the invoices that a
  # payment pays.
  #
  # - `parties`: the issuer and the receiver, each { title:, name:, facts: }.
  # - `facts` and `totals`: { label => value }.
  # - `sections`: each { kind:, title:, facts:, heads:, rows: }, a list of facts, a table or
  #   both. `kind` says what the section is, so that a page can choose where it goes:
  #   :concepts, :related, :payroll (the facts of a payroll receipt), :payroll_lines,
  #   :payment, :withheld, and :other for any other complement.
  # - `stamp`: what a printed representation adds, each a String or nil: the number of the
  #   issuer's `certificate` and its `seal`, the `sat_certificate` and the `sat_seal`, the
  #   `certifier` (an RFC), the original string of the SAT's stamp (`chain`), and `url`, the
  #   address of the SAT's check of a CFDI, which goes into its QR code.
  #
  # A value is a String, an Integer (money, in millionths), { uuid: } (another document,
  # which the page links when the ledger has it) or [value, note].
  CfdiDetail = Data.define(:folio, :parties, :facts, :sections, :totals, :stamp)

  class CfdiDetail
    # The XML goes through the checks of the intake (CfdiDocument.root) before the parser.
    def self.read(xml)
      root = CfdiDocument.root(xml)
      detail = (root.name == 'Comprobante' ? Invoice : Retention).read(root)
      detail.with(sections: detail.sections.reject { |section| section[:facts].empty? && section[:rows].empty? })
    rescue ArgumentError, TypeError # BigDecimal on a value that is not a number
      raise CfdiDocument::Invalid, 'El documento tiene un importe que no se puede leer'
    end

    # How each part reads an element. In a spec, { label => attribute }, a Symbol is money
    # and a list is the names that the versions of the document give one attribute.
    module Reader
      include CfdiDocument::Xml

      # The stamp of a retención 1.0 is version 1.0: its names start in lower case, and it
      # has no certifier.
      SEALS = { sat_certificate: %w[NoCertificadoSAT noCertificadoSAT], sat_seal: %w[SelloSAT selloSAT],
                certifier: 'RfcProvCertif' }.freeze
      # The original string of the stamp, in the order of the SAT's rule. `Leyenda` is optional.
      CHAIN = [%w[Version version], 'UUID', 'FechaTimbrado', 'RfcProvCertif', 'Leyenda', %w[SelloCFD selloCFD],
               %w[NoCertificadoSAT noCertificadoSAT]].freeze

      private

      def seals(root)
        stamp = stamp(root)
        chain = CHAIN.filter_map { |names| value(stamp, names) }
        texts(stamp, SEALS).merge(certificate: value(root, 'NoCertificado', 'NumCert'), seal: value(root, 'Sello'),
                                  chain: "||#{chain.join('|')}||")
      end

      def cell(label, element, name)
        names = Array(name)
        text = value(element, *names.map(&:to_s))
        return micros(text) if text && names.first.is_a?(Symbol)

        CfdiCatalogs::BY_LABEL.fetch(label, {}).fetch(text, text)&.sub(/\A(\d{4}-\d\d-\d\d)T/, '\1 ')
      end

      def facts(element, spec) = spec.to_h { |label, name| [label, cell(label, element, name)] }.compact

      # A table with one row per element. The block gives the first cell of a row.
      def table(kind, title, first, elements, spec)
        rows = elements.map { |element| [yield(element), *spec.map { |label, name| cell(label, element, name) }] }
        { kind: kind, title: title, facts: {}, heads: [first, *spec.keys], rows: rows }
      end

      def party(title, element, name, spec) = { title: title, name: value(element, name), facts: facts(element, spec) }
      def stamp(root) = child(child(root, 'Complemento'), 'TimbreFiscalDigital')
      def tax(code) = CfdiCatalogs::TAXES.fetch(code, code)
    end

    # A CFDI: its concepts, then what its complements say.
    module Invoice
      extend Reader

      ISSUER = { 'RFC' => 'Rfc', 'Régimen fiscal' => 'RegimenFiscal' }.freeze
      RECEIVER = { 'RFC' => 'Rfc', 'Uso' => 'UsoCFDI', 'Régimen fiscal' => 'RegimenFiscalReceptor',
                   'Código postal' => 'DomicilioFiscalReceptor', 'Residencia fiscal' => 'ResidenciaFiscal',
                   'Identificación fiscal' => 'NumRegIdTrib' }.freeze
      FACTS = { 'Fecha' => 'Fecha', 'Lugar de expedición' => 'LugarExpedicion', 'Forma de pago' => 'FormaPago',
                'Método de pago' => 'MetodoPago', 'Condiciones de pago' => 'CondicionesDePago',
                'Moneda' => 'Moneda', 'Tipo de cambio' => 'TipoCambio' }.freeze
      STAMP = { 'Folio fiscal' => 'UUID', 'Timbrado' => 'FechaTimbrado' }.freeze
      CONCEPT = { 'Cantidad' => 'Cantidad', 'Unidad' => %w[Unidad ClaveUnidad], 'Precio unitario' => :ValorUnitario,
                  'Descuento' => :Descuento, 'Importe' => :Importe }.freeze
      VERIFY = 'https://verificacfdi.facturaelectronica.sat.gob.mx/default.aspx'

      class << self
        def read(root)
          complement = child(root, 'Complemento')
          CfdiDetail.new(folio: folio(root), parties: parties(root),
                         facts: facts(root, FACTS).merge(facts(stamp(root), STAMP)),
                         sections: [concepts(root), *related(root), *Complements.sections(complement)],
                         totals: totals(root), stamp: seals(root).merge(url: url(root)))
        end

        private

        def folio(root) = [value(root, 'Serie'), value(root, 'Folio')].compact.join(' ')

        # What the QR code of Anexo 20 holds: the address of the SAT's check with the folio
        # fiscal, both RFC, the total as the document writes it, and the last eight
        # characters of the issuer's seal.
        def url(root)
          rfcs = %w[Emisor Receptor].map { |name| URI.encode_www_form_component(value(child(root, name), 'Rfc')) }
          "#{VERIFY}?id=#{value(stamp(root), 'UUID')}&re=#{rfcs.first}&rr=#{rfcs.last}&tt=#{value(root, 'Total')}" \
            "&fe=#{value(root, 'Sello').to_s.chars.last(8).join}"
        end

        def parties(root)
          [party('Emisor', child(root, 'Emisor'), 'Nombre', ISSUER),
           party('Receptor', child(root, 'Receptor'), 'Nombre', RECEIVER)]
        end

        # The one concept of a payment receipt says nothing: 'Pago', with no amount.
        def concepts(root)
          return table(:concepts, 'Conceptos', nil, [], {}) if value(root, 'TipoDeComprobante') == 'P'

          concepts = children(child(root, 'Conceptos'), 'Concepto')
          table(:concepts, 'Conceptos', 'Descripción', concepts, CONCEPT) do |concept|
            [value(concept, 'Descripcion'), note(concept)]
          end
        end

        # Under the description: the SAT's product code, the seller's own, and the property
        # or the customs entry that the concept names.
        def note(concept)
          [value(concept, 'ClaveProdServ'), value(concept, 'NoIdentificacion'),
           *children(concept, 'CuentaPredial').map { |predial| "Predial #{value(predial, 'Numero')}" },
           *children(concept, 'InformacionAduanera').map { |entry| "Pedimento #{value(entry, 'NumeroPedimento')}" }]
            .compact.join(' · ')
        end

        def related(root)
          children(root, 'CfdiRelacionados').map do |group|
            relation = value(group, 'TipoRelacion')
            title = "Documentos relacionados: #{CfdiCatalogs::RELATIONS.fetch(relation, relation)}"
            related = children(group, 'CfdiRelacionado')
            table(:related, title, 'Documento', related, {}) { |doc| { uuid: value(doc, 'UUID') } }
          end
        end

        # A payment receipt has no amounts of its own.
        def totals(root)
          return {} if value(root, 'TipoDeComprobante') == 'P'

          taxes = child(root, 'Impuestos')
          discount = micros(value(root, 'Descuento'))
          { 'Subtotal' => micros(value(root, 'SubTotal')), 'Descuento' => (discount unless discount.zero?),
            **tax_lines(children(child(taxes, 'Traslados'), 'Traslado'), ''),
            **tax_lines(children(child(taxes, 'Retenciones'), 'Retencion'), ' retenido'),
            'Total' => micros(value(root, 'Total')) }.compact
        end

        # 'IVA 16%' => its sum. An exempt tax has no amount.
        def tax_lines(elements, suffix)
          elements.each_with_object(Hash.new(0)) do |element, sums|
            sums["#{tax(value(element, 'Impuesto'))}#{rate(element)}#{suffix}"] += micros(value(element, 'Importe'))
          end
        end

        def rate(element)
          factor = value(element, 'TipoFactor')
          rate = value(element, 'TasaOCuota')
          return ' exento' if factor == 'Exento'
          return '' unless rate && factor == 'Tasa'

          " #{(BigDecimal(rate) * 100).to_s('F').sub(/\.0+\z/, '')}%"
        end
      end
    end

    # A CFDI de retenciones. Its two versions name the same things differently.
    module Retention
      extend Reader

      ISSUER = { 'RFC' => %w[RfcE RFCEmisor], 'Régimen fiscal' => 'RegimenFiscalE' }.freeze
      RECEIVER = { 'RFC' => %w[RfcR RFCRecep], 'CURP' => %w[CurpR CURPR], 'Código postal' => 'DomicilioFiscalR' }.freeze
      FACTS = { 'Fecha' => 'FechaExp', 'Descripción' => 'DescRetenc', 'Lugar de expedición' => 'LugarExpRetenc' }.freeze
      STAMP = Invoice::STAMP
      WITHHELD = { 'Base' => :BaseRet, 'Tipo de pago' => 'TipoPagoRet', 'Monto' => %i[MontoRet montoRet] }.freeze
      TOTALS = { 'Monto de la operación' => %i[MontoTotOperacion montoTotOperacion],
                 'Gravado' => %i[MontoTotGrav montoTotGrav], 'Exento' => %i[MontoTotExent montoTotExent],
                 'Retenido' => %i[MontoTotRet montoTotRet] }.freeze

      class << self
        def read(root)
          totals = child(root, 'Totales')
          CfdiDetail.new(folio: value(root, 'FolioInt').to_s, parties: parties(root),
                         facts: facts(root, FACTS).merge(period(child(root, 'Periodo')), facts(stamp(root), STAMP)),
                         sections: [withheld(totals), *Complements.sections(child(root, 'Complemento'))],
                         totals: facts(totals, TOTALS), stamp: seals(root))
        end

        private

        def parties(root)
          [party('Emisor', child(root, 'Emisor'), 'NomDenRazSocE', ISSUER),
           party('Receptor', child(child(root, 'Receptor'), 'Nacional'), 'NomDenRazSocR', RECEIVER)]
        end

        def period(element)
          { 'Periodo' => "Meses #{value(element, 'MesIni')} a #{value(element, 'MesFin')} " \
                         "de #{value(element, 'Ejercicio', 'Ejerc')}" }
        end

        # A retención can leave the code of the tax out, and that amount is ISR (see CfdiDocument).
        def withheld(totals)
          table(:withheld, 'Impuestos retenidos', 'Impuesto', children(totals, 'ImpRetenidos'), WITHHELD) do |line|
            tax(value(line, 'ImpuestoRet', 'Impuesto') || CfdiDocument::Xml::ISR)
          end
        end
      end
    end

    # What the complements of a document say: a payroll receipt, a payment receipt, and
    # any other block (interest, dividends, a charity's permit) as the list of its attributes.
    module Complements
      extend Reader

      PAYROLL = { 'Fecha de pago' => 'FechaPago', 'Días pagados' => 'NumDiasPagados' }.freeze
      WORKER = { 'Puesto' => 'Puesto', 'Número de empleado' => 'NumEmpleado',
                 'Salario diario integrado' => :SalarioDiarioIntegrado }.freeze
      # The title of a table of a payroll receipt => its group, its element and its columns.
      PAYROLL_LINES = { 'Percepciones' => ['Percepciones', 'Percepcion',
                                           { 'Gravado' => :ImporteGravado, 'Exento' => :ImporteExento }],
                        'Deducciones' => ['Deducciones', 'Deduccion', { 'Importe' => :Importe }],
                        'Otros pagos' => ['OtrosPagos', 'OtroPago', { 'Importe' => :Importe }] }.freeze
      PAYMENT = { 'Forma de pago' => 'FormaDePagoP', 'Moneda' => 'MonedaP', 'Tipo de cambio' => 'TipoCambioP',
                  'Monto' => :Monto, 'Operación' => 'NumOperacion' }.freeze
      PAID = { 'Parcialidad' => 'NumParcialidad', 'Saldo anterior' => :ImpSaldoAnt, 'Pagado' => :ImpPagado,
               'Saldo insoluto' => :ImpSaldoInsoluto }.freeze
      OWN = %w[TimbreFiscalDigital Nomina Pagos].freeze
      # Not a fact of the document: the version and the schema of a block.
      SKIPPED = /\A(?:xmlns|xsi|version\z)/i
      MONEY = /\A-?\d+\.\d{2,6}\z/

      class << self
        def sections(complement)
          blocks = complement ? complement.elements.to_a : []
          [*children(complement, 'Nomina').flat_map { |nomina| payroll(nomina) },
           *children(child(complement, 'Pagos'), 'Pago').map { |payment| payment(payment) },
           *blocks.reject { |block| OWN.include?(block.name) }.map { |block| other(block) }]
        end

        private

        def payroll(nomina)
          period = { 'Periodo' => "#{value(nomina, 'FechaInicialPago')} a #{value(nomina, 'FechaFinalPago')}" }
          facts = facts(nomina, PAYROLL).merge(period, facts(child(nomina, 'Receptor'), WORKER))
          [{ kind: :payroll, title: 'Nómina', facts: facts, heads: [], rows: [] },
           *PAYROLL_LINES.map do |title, (group, name, spec)|
             table(:payroll_lines, title, 'Concepto', children(child(nomina, group), name), spec) do |line|
               [value(line, 'Concepto'), value(line, 'Clave')]
             end
           end]
        end

        def payment(payment)
          title = "Pago del #{value(payment, 'FechaPago').to_s[0, 10]}"
          paid = table(:payment, title, 'Documento', children(payment, 'DoctoRelacionado'), PAID) do |doc|
            [{ uuid: value(doc, 'IdDocumento') }, [value(doc, 'Serie'), value(doc, 'Folio')].compact.join(' ')]
          end
          paid.merge(facts: facts(payment, PAYMENT))
        end

        # ponytail: one fact per attribute name, so the second of two equal children of a
        # block replaces the first. Make it a table if a real document needs both.
        def other(block)
          facts = attributes(block).to_h do |attribute|
            [label(attribute.name), attribute.value.match?(MONEY) ? micros(attribute.value) : attribute.value]
          end
          { kind: :other, title: label(block.name), facts: facts, heads: [], rows: [] }
        end

        def attributes(block)
          REXML::XPath.match(block, 'descendant-or-self::*').flat_map { |element| element.attributes.to_a }
                      .reject { |attribute| attribute.expanded_name.match?(SKIPPED) }
        end

        def label(name) = CfdiCatalogs::LABELS.fetch(name, name)
      end
    end
  end
end
