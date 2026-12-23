# frozen_string_literal: true

require 'test_helper'

# The fixtures in test/fixtures/cfdi are invented: no real person or company.
class CfdiDocumentTest < Minitest::Test
  include TestHelpers

  Document = Dineritos::CfdiDocument

  def xml(name) = File.binread(fixture_path("cfdi/#{name}.xml")).force_encoding('UTF-8')
  def parse(name) = Document.parse(xml(name))
  def paid(doc) = doc.lines.drop(1).map { |line| line.values_at(:kind, :code, :amount) }

  def test_an_invoice_gives_its_row_and_one_line_per_concept
    doc = parse('ingreso')

    assert_equal 'aaaaaaaa-0000-4000-8000-000000000001', doc.uuid, 'the UUID in lower case'
    assert_equal({ kind: 'cfdi', type: 'I', issued_at: '2025-03-10T09:58:12', year: 2025, currency: 'MXN', rate: '1.0',
                   subtotal: 1_000_000_000, discount: 100_000_000, total: 1_044_000_000, tax: 144_000_000,
                   isr_withheld: 0, iva_withheld: 0, payment_form: '04', payment_method: 'PUE',
                   issuer_rfc: 'TIE010101AB2', issuer_name: 'TIENDA DE EJEMPLO & HIJOS', receiver_rfc: 'PEPJ800101AB1',
                   receiver_name: 'JUAN PEREZ PEREZ', use: 'G03' }, doc.fields.except(:uuid))
    assert_equal [{ kind: 'concepto', code: '53131600', description: 'Jabón de manos, 500 ml', sku: '1_B000000001_1',
                    quantity: '2', amount: 500_000_000, discount: 100_000_000, position: 0 },
                  { kind: 'concepto', code: '14111700', description: 'Papel, 12 rollos', sku: nil, quantity: '1',
                    amount: 500_000_000, discount: 0, position: 1 }], doc.lines
  end

  def test_a_cfdi_3_3_without_names_and_another_currency
    assert_nil parse('deduccion').fields[:receiver_name]
    assert_equal 'D01', parse('deduccion').fields[:use]
    assert_equal %w[USD 20.5], parse('emitida').fields.values_at(:currency, :rate)
  end

  # Two Nomina blocks add up. The tax year is the year of the pay date, not of the issue.
  def test_a_payroll_receipt_adds_its_blocks_and_takes_the_year_of_its_pay_date
    doc = parse('nomina')

    assert_equal({ type: 'N', issued_at: '2026-01-02T08:00:00', paid_on: '2025-12-30', year: 2025,
                   taxed: 10_200_000_000, exempt: 300_000_000, isr_withheld: 1_900_000_000, total: 8_200_000_000 },
                 doc.fields.slice(:type, :issued_at, :paid_on, :year, :taxed, :exempt, :isr_withheld, :total))
    payroll = doc.lines.drop(1) # after its one concept
    lines = payroll.map { |line| line.values_at(:kind, :code, :amount, :taxed) }
    assert_equal [['percepcion', '001', 9_000_000_000, 9_000_000_000],
                  ['percepcion', '002', 1_000_000_000, 700_000_000],
                  ['deduccion', '001', 250_000_000, nil], ['deduccion', '002', 1_800_000_000, nil],
                  ['deduccion', '004', 150_000_000, nil], ['otro_pago', '002', 0, nil],
                  ['percepcion', '038', 500_000_000, 500_000_000], ['deduccion', '002', 100_000_000, nil]], lines
    assert_equal((0..8).to_a, doc.lines.map { |line| line[:position] })
  end

  # The Total of a payment receipt is 0 and its currency XXX: the row takes what its payment
  # says, and each invoice that it pays is a line.
  def test_a_payment_receipt_takes_the_amount_the_day_and_the_form_of_its_payment
    doc = parse('pago')

    assert_equal ['P', 'MXN', 499_000_000, '1.0', '2025-05-02', '03', 2025],
                 doc.fields.values_at(:type, :currency, :total, :rate, :paid_on, :payment_form, :year)
    assert_equal [['pagado', 'aaaaaaaa-0000-4000-8000-000000000001', 499_000_000],
                  ['pagado', 'bbbbbbbb-0000-4000-8000-000000000099', 0]],
                 paid(doc)
  end

  # Pagos 1.0 can leave out ImpPagado of the one invoice of a payment: it is the payment.
  # An IdDocumento that is no folio fiscal (the standard allows an operation number) is no line.
  def test_a_payment_receipt_1_0_without_imp_pagado
    old = xml('pago').sub('<pago20:Totales MontoTotalPagos="499.00"/>', '').sub(' ImpPagado="499.00"', '')
                     .sub('BBBBBBBB-0000-4000-8000-000000000099', 'OPERACION 17')
    doc = Dineritos::CfdiDocument.parse(old)

    assert_equal [['pagado', 'aaaaaaaa-0000-4000-8000-000000000001', 0]],
                 paid(doc), 'two invoices: no guess'

    one = Dineritos::CfdiDocument.parse(old.sub(/<pago20:DoctoRelacionado IdDocumento="OPERACION 17"[^>]*>/, ''))

    assert_equal [['pagado', 'aaaaaaaa-0000-4000-8000-000000000001', 499_000_000]],
                 paid(one)
  end

  # Two payments in two currencies have no one amount: the row keeps XXX.
  def test_a_payment_receipt_of_two_currencies_has_no_amount
    two = xml('pago').sub('</pago20:Pagos>', '<pago20:Pago FechaPago="2025-05-03T12:00:00" FormaDePagoP="03" ' \
                                             'MonedaP="USD" TipoCambioP="20" Monto="5.00"/></pago20:Pagos>')

    assert_equal ['XXX', 0, nil], Dineritos::CfdiDocument.parse(two).fields.values_at(:currency, :total, :paid_on)
  end

  # The tax year is the one that the document states, not the year of its issue.
  def test_a_retencion_2_0_with_its_interest
    doc = parse('intereses')

    assert_equal({ uuid: 'aaaaaaaa-0000-4000-8000-000000000006', kind: 'retencion', type: '16',
                   issued_at: '2026-02-17T17:55:28', year: 2025, issuer_rfc: 'BAN010101AB6',
                   issuer_name: 'BANCO DE EJEMPLO', receiver_rfc: 'PEPJ800101AB1', receiver_name: 'JUAN PEREZ PEREZ',
                   total: 600_000_000, taxed: 600_000_000, exempt: 0, isr_withheld: 70_500_000, iva_withheld: 0 },
                 doc.fields)
    assert_equal [{ kind: 'interes', amount: 1_000_000_000, taxed: 600_000_000, position: 0 }], doc.lines
  end

  # Version 1.0 names its attributes differently, and its dates carry a time zone.
  def test_a_retencion_1_0_with_two_taxes_withheld
    doc = parse('renta')

    assert_equal ['05', '2025-09-03T06:08:38', 2025, 'FON010101AB7', nil, 123_240_000, 12_320_000, 19_710_000],
                 doc.fields.values_at(:type, :issued_at, :year, :issuer_rfc, :issuer_name, :total, :isr_withheld,
                                      :iva_withheld)
    assert_empty doc.lines
  end

  def test_a_retencion_with_a_loss_and_a_tax_without_its_code
    xml = File.binread(fixture_path('cfdi/intereses.xml')).sub('Perdida="0.00"', 'Perdida="12.50"')
              .sub(' ImpuestoRet="001"', '')
    doc = Document.parse(xml)

    assert_equal([['interes', 1_000_000_000], ['perdida', 12_500_000]], doc.lines.map do |line|
      line.values_at(:kind, :amount)
    end)
    assert_equal 70_500_000, doc.fields[:isr_withheld], 'a tax without a code counts as ISR'
  end

  def test_what_is_not_a_document_is_refused_with_a_reason
    ingreso = File.binread(fixture_path('cfdi/ingreso.xml'))
    { 'no es XML' => 'hola', 'no es XML ' => '', 'DOCTYPE' => %(<!DOCTYPE x [<!ENTITY a "b">]>#{ingreso}),
      'No es un CFDI' => '<html xmlns="http://www.w3.org/1999/xhtml"/>',
      'No es un CFDI ' => ingreso.gsub('cfdi:Comprobante', 'cfdi:Otro'),
      'solo 3.3 y 4.0' => ingreso.sub('Version="4.0"', 'Version="3.2"'),
      'timbre' => ingreso.sub(/<tfd:.*?>/m, ''), 'timbre ' => ingreso.sub('AAAAAAAA-0000', '../../x-0000'),
      'le falta Fecha' => ingreso.sub(/ Fecha="[^"]*"/, ''), 'le falta Rfc' => ingreso.sub(' Rfc="TIE010101AB2"', ''),
      'importe o una fecha' => ingreso.sub('Total="1044.00"', 'Total="mil"'),
      '512 KB' => ingreso.sub('<cfdi:Conceptos>', "<!-- #{'x' * Document::MAX_BYTES} --><cfdi:Conceptos>"),
      'UTF-8' => ingreso.sub('Jab'.b, "\xF3".b) }.each do |reason, xml|
      error = assert_raises(Document::Invalid, reason) { Document.parse(xml) }
      assert_includes error.message, reason.strip
    end
  end

  def test_a_foreign_receiver_of_a_retencion_is_refused
    xml = File.binread(fixture_path('cfdi/intereses.xml')).gsub('retenciones:Nacional', 'retenciones:Extranjero')

    assert_includes assert_raises(Document::Invalid) { Document.parse(xml) }.message, 'extranjero'
  end
end
