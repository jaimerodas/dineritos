# frozen_string_literal: true

require 'bigdecimal'
require 'date'
require 'rexml/document'

module Dineritos
  # One tax document, read from its XML: a CFDI 3.3 or 4.0 (an invoice, a payroll receipt, a
  # payment receipt) or a CFDI de retenciones 1.0 or 2.0 (interest, dividends, rent).
  # `fields` are the columns of its row in `cfdis` and `lines` the rows of `cfdi_lines`,
  # both with the column names as keys. Money is an integer of millionths.
  #
  # The XML comes from a person, so this is a trust boundary. A document with a DOCTYPE is
  # refused before the parser sees it, so it defines no entity. The UUID becomes a key of
  # the bucket and a file name, so it must be a UUID.
  CfdiDocument = Data.define(:fields, :lines) do
    def uuid = fields[:uuid]
  end

  class CfdiDocument
    # What the person sent is not a document that the app takes. The message is for them.
    class Invalid < StandardError; end

    # The largest in six years of one person's documents was 12 KB.
    MAX_BYTES = 512 * 1024
    UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
    # The root element of each namespace that the app reads.
    ROOTS = { 'http://www.sat.gob.mx/cfd/3' => 'Comprobante', 'http://www.sat.gob.mx/cfd/4' => 'Comprobante',
              'http://www.sat.gob.mx/esquemas/retencionpago/1' => 'Retenciones',
              'http://www.sat.gob.mx/esquemas/retencionpago/2' => 'Retenciones' }.freeze

    # How Invoice and Retention read an element. A name can be a list: the two versions of
    # a retención name the same things differently (RfcE and RFCEmisor), and the first
    # name that the element has is the one.
    module Xml
      # A withheld tax by the last two digits of its code: a CFDI and a retención 2.0 say
      # 001 and 002, a retención 1.0 says 01 and 02.
      ISR = '01'
      IVA = '02'

      private

      def child(element, name) = children(element, name).first
      def children(element, name) = element ? element.elements.to_a.select { |child| child.name == name } : []
      def value(element, *names) = names.flatten.filter_map { |name| element&.attributes&.[](name) }.first

      # A document without this attribute is not valid.
      def at(element, *names)
        value(element, *names) || raise(Invalid, "Al documento le falta #{names.flatten.first}")
      end

      def micros(text) = text ? (BigDecimal(text) * 1_000_000).round : 0
      def texts(element, names) = names.transform_values { |name| value(element, name) }
      def amounts(element, names) = names.transform_values { |name| micros(value(element, name)) }

      # A retención can leave the code of the tax out, and that amount counts as ISR, the
      # tax that every retención withholds.
      def withheld(elements, tax, amount)
        sums = elements.each_with_object(Hash.new(0)) do |element, totals|
          totals[(value(element, tax) || ISR)[-2..]] += micros(value(element, amount))
        end
        { isr_withheld: sums[ISR], iva_withheld: sums[IVA] }
      end
    end

    extend Xml

    def self.parse(xml)
      root = root(xml)
      fields, lines = (root.name == 'Comprobante' ? Invoice : Retention).read(root)
      new(fields: fields.merge(uuid: uuid_of(root)),
          lines: lines.each_with_index.map { |line, position| line.merge(position: position) })
    rescue ArgumentError, TypeError # BigDecimal, Integer or Date on a value that is not one
      raise Invalid, 'El documento tiene un importe o una fecha que no se puede leer'
    end

    # The root of a document that the app takes, after the checks that come before the parser.
    def self.root(xml)
      root = root_of(xml)
      raise Invalid, 'No es un CFDI ni un CFDI de retenciones' unless root.name == ROOTS[root.namespace]

      root
    end

    def self.root_of(xml)
      raise Invalid, 'El documento pasa de 512 KB' if xml.bytesize > MAX_BYTES

      text = xml.dup.force_encoding(Encoding::UTF_8)
      raise Invalid, 'El documento no es UTF-8' unless text.valid_encoding?
      raise Invalid, 'El documento tiene un DOCTYPE' if text.match?(/<!DOCTYPE/i)

      REXML::Document.new(text).root || raise(Invalid, 'El documento no es XML')
    rescue REXML::ParseException
      raise Invalid, 'El documento no es XML'
    end

    # The SAT's stamp, which every valid document has.
    def self.uuid_of(root)
      uuid = value(child(child(root, 'Complemento'), 'TimbreFiscalDigital'), 'UUID').to_s.downcase
      raise Invalid, 'El documento no tiene timbre del SAT' unless uuid.match?(UUID)

      uuid
    end
    private_class_method :root_of, :uuid_of

    # A CFDI: [fields, lines]. Its lines are its concepts and, in a payroll receipt, each
    # percepción, deducción and otro pago.
    module Invoice
      extend Xml

      TEXT = { payment_form: 'FormaPago', payment_method: 'MetodoPago' }.freeze
      MONEY = { subtotal: 'SubTotal', discount: 'Descuento', total: 'Total' }.freeze
      PAYMENT = { currency: 'MonedaP', payment_form: 'FormaDePagoP' }.freeze
      CONCEPT = { code: 'ClaveProdServ', description: 'Descripcion', sku: 'NoIdentificacion',
                  quantity: 'Cantidad' }.freeze
      CONCEPT_MONEY = { amount: 'Importe', discount: 'Descuento' }.freeze
      # The kind of a payroll line => its group, its element and the attribute with its code.
      PAYROLL = { 'percepcion' => %w[Percepciones Percepcion TipoPercepcion],
                  'deduccion' => %w[Deducciones Deduccion TipoDeduccion],
                  'otro_pago' => %w[OtrosPagos OtroPago TipoOtroPago] }.freeze
      ISR = %w[deduccion 002].freeze

      class << self
        def read(root)
          supported(root)
          complement = child(root, 'Complemento')
          payroll = children(complement, 'Nomina')
          payments = children(child(complement, 'Pagos'), 'Pago')
          lines = concepts(root) + payroll.flat_map { |nomina| payroll_lines(nomina) } + paid_lines(payments)
          [fields(root).merge(payroll_fields(payroll, lines), payment_fields(payments)), lines]
        end

        private

        def supported(root)
          version = value(root, 'Version')
          raise Invalid, "CFDI versión #{version || 'desconocida'}: solo 3.3 y 4.0" unless %w[3.3 4.0].include?(version)
        end

        def fields(root)
          issued_at = at(root, 'Fecha')[0, 19]
          { kind: 'cfdi', type: at(root, 'TipoDeComprobante'), issued_at: issued_at, year: Integer(issued_at[0, 4]),
            currency: value(root, 'Moneda') || 'MXN', rate: rate(root, 'TipoCambio'),
            **texts(root, TEXT), **amounts(root, MONEY), **parties(root), **taxes(root) }
        end

        def rate(element, name) = BigDecimal(value(element, name) || '1').to_s('F')

        def parties(root)
          issuer = child(root, 'Emisor')
          receiver = child(root, 'Receptor')
          { issuer_rfc: at(issuer, 'Rfc').upcase, issuer_name: value(issuer, 'Nombre'),
            receiver_rfc: at(receiver, 'Rfc').upcase, receiver_name: value(receiver, 'Nombre'),
            use: value(receiver, 'UsoCFDI') }
        end

        def taxes(root)
          taxes = child(root, 'Impuestos')
          { tax: micros(value(taxes, 'TotalImpuestosTrasladados')),
            **withheld(children(child(taxes, 'Retenciones'), 'Retencion'), 'Impuesto', 'Importe') }
        end

        def concepts(root)
          children(child(root, 'Conceptos'), 'Concepto').map do |concept|
            { kind: 'concepto', **texts(concept, CONCEPT), **amounts(concept, CONCEPT_MONEY) }
          end
        end

        # A payroll receipt can hold two Nomina blocks, the ordinary and the extraordinary pay.
        def payroll_lines(nomina)
          PAYROLL.flat_map do |kind, (group, name, code)|
            children(child(nomina, group), name).map do |line|
              { kind: kind, code: value(line, code), description: value(line, 'Concepto'),
                **payroll_amounts(kind, line) }
            end
          end
        end

        # A percepción states its taxed and its exempt part, and its amount is the two.
        def payroll_amounts(kind, line)
          return { amount: micros(value(line, 'Importe')) } unless kind == 'percepcion'

          taxed = micros(value(line, 'ImporteGravado'))
          { amount: taxed + micros(value(line, 'ImporteExento')), taxed: taxed }
        end

        # The tax year of a payroll receipt is the year of its pay date, not of its issue.
        def payroll_fields(payroll, lines)
          return {} if payroll.empty?

          paid_on = Date.iso8601(at(payroll.first, 'FechaPago'))
          income = lines.select { |line| line[:kind] == 'percepcion' }
          taxed = income.sum { |line| line[:taxed] }
          { paid_on: paid_on.iso8601, year: paid_on.year, taxed: taxed,
            exempt: income.sum { |line| line[:amount] } - taxed, isr_withheld: isr(lines) }
        end

        # The Total of a payment receipt is 0 and its currency XXX (the SAT's rule). So its
        # row takes what its payments say (Pagos 1.0 and 2.0): `total` is what was paid, in
        # the currency of the payment, `paid_on` the day that the money came, and
        # `payment_form` how. The tax year stays the one of its date.
        # ponytail: payments in two currencies have no one amount, and the row keeps XXX.
        def payment_fields(payments)
          first = payments.first
          return {} unless first && payments.map { |payment| value(payment, 'MonedaP') }.uniq.one?

          { total: payments.sum { |payment| micros(value(payment, 'Monto')) }, **texts(first, PAYMENT),
            rate: rate(first, 'TipoCambioP'), paid_on: Date.iso8601(at(first, 'FechaPago')[0, 10]).iso8601 }
        end

        # Each invoice that a payment pays is a line: `code` is its folio fiscal and `amount`
        # what the payment paid of it, in the currency of the invoice. Pagos 1.0 can leave
        # ImpPagado out when the payment has one invoice: then it is the whole payment.
        def paid_lines(payments)
          payments.flat_map do |payment|
            related = children(payment, 'DoctoRelacionado')
            related.filter_map do |doc|
              uuid = value(doc, 'IdDocumento').to_s.downcase
              paid = value(doc, 'ImpPagado') || (value(payment, 'Monto') if related.one?)
              { kind: 'pagado', code: uuid, amount: micros(paid) } if uuid.match?(UUID)
            end
          end
        end

        def isr(lines) = lines.sum { |line| line.values_at(:kind, :code) == ISR ? line[:amount] : 0 }
      end
    end

    # A CFDI de retenciones: [fields, lines]. Its lines are the interest that it states.
    module Retention
      extend Xml

      MONEY = { total: %w[MontoTotOperacion montoTotOperacion], taxed: %w[MontoTotGrav montoTotGrav],
                exempt: %w[MontoTotExent montoTotExent] }.freeze

      class << self
        # The tax year is the one that the document states, not the year of its issue.
        def read(root)
          totals = child(root, 'Totales')
          fields = { kind: 'retencion', type: at(root, 'CveRetenc'), issued_at: at(root, 'FechaExp')[0, 19],
                     year: Integer(at(child(root, 'Periodo'), 'Ejercicio', 'Ejerc')), **parties(root),
                     **amounts(totals, MONEY),
                     **withheld(children(totals, 'ImpRetenidos'), %w[ImpuestoRet Impuesto], %w[MontoRet montoRet]) }
          [fields, interest(child(child(root, 'Complemento'), 'Intereses'))]
        end

        private

        def parties(root)
          issuer = child(root, 'Emisor')
          receiver = child(child(root, 'Receptor'), 'Nacional')
          raise Invalid, 'La retención es de un receptor extranjero' unless receiver

          { issuer_rfc: at(issuer, 'RfcE', 'RFCEmisor').upcase, issuer_name: value(issuer, 'NomDenRazSocE'),
            receiver_rfc: at(receiver, 'RfcR', 'RFCRecep').upcase, receiver_name: value(receiver, 'NomDenRazSocR') }
        end

        # For interest, the total of a retención is not reliable: one bank puts the real
        # interest there and another the nominal. The Intereses block states both.
        def interest(block)
          return [] unless block

          loss = micros(value(block, 'Perdida'))
          [{ kind: 'interes', **amounts(block, amount: 'MontIntNominal', taxed: 'MontIntReal') },
           ({ kind: 'perdida', amount: loss } unless loss.zero?)].compact
        end
      end
    end
  end
end
