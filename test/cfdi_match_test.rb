# frozen_string_literal: true

require 'test_helper'
require 'bigdecimal'

# Which invoice a charge of a statement most likely paid. The documents are the invented
# ones of test/fixtures/cfdi: 'ingreso' is 1,044.00 MXN on 2025-03-10, with two concepts.
class CfdiMatchTest < Minitest::Test
  include TestHelpers

  UUID = 'aaaaaaaa-0000-4000-8000-000000000001'

  def setup
    @dir = enter_test_ledger
    File.write(File.join(@dir, 'main.beancount'), "2025-01-01 open Assets:Bank\n")
  end

  def teardown = leave_test_ledger

  def row(line, date, amount, currency = 'MXN')
    { line: line, date: date, amount: BigDecimal(amount), currency: currency }
  end

  def match(*rows) = Dineritos::CfdiMatch.of(rows)

  def test_a_charge_of_the_amount_of_an_invoice_within_three_days_is_its_match
    store_cfdi('ingreso')

    found = match(row(1, '2025-03-13', '-1044.00'), row(5, '2025-03-10', '-99.00'))

    assert_equal [1], found.keys
    assert_equal Dineritos::CfdiMatch::Match.new(uuid: UUID, issuer: 'TIENDA DE EJEMPLO & HIJOS',
                                                 text: 'Jabón de manos, 500 ml; Papel, 12 rollos',
                                                 narration: 'Jabón de manos, 500 ml y 1 más'), found[1]
  end

  # An invoice that has a payment receipt is no match by its own day: its receipt is, by the
  # day and the amount of its payment, and the narration says what the invoice bought.
  def test_a_payment_receipt_is_the_match_of_the_charge_that_paid_it
    store_cfdi('ingreso')
    store_cfdi('pago')

    found = match(row(1, '2025-03-10', '-1044.00'), row(5, '2025-04-24', '-499.00'), row(9, '2025-04-20', '-499.00'))

    assert_equal [5], found.keys, 'not the invoice, and not a charge more than ten days from the payment'
    assert_equal ['aaaaaaaa-0000-4000-8000-000000000005', 'TELEFONOS DE EJEMPLO', 'Jabón de manos, 500 ml y 1 más'],
                 [found[5].uuid, found[5].issuer, found[5].narration]

    File.write(File.join(@dir, 'main.beancount'), <<~BEAN)
      2025-03-10 * "Tienda"
        cfdi: "#{UUID}"
        Assets:Bank  -1044.00 MXN
        Expenses:Home
    BEAN

    assert_empty match(row(5, '2025-04-24', '-499.00')), 'the receipt shares the link of its invoice'
  end

  def test_another_day_another_currency_a_credit_or_an_issued_invoice_is_no_match
    store_cfdi('ingreso')
    store_cfdi('emitida')

    assert_empty match(row(1, '2025-03-14', '-1044.00'))
    assert_empty match(row(1, '2025-03-10', '-1044.00', 'USD'))
    assert_empty match(row(1, '2025-03-10', '1044.00'))
    assert_empty match(row(1, '2025-04-02', '-1000.00', 'USD')), 'the invoice that the person issued'
    assert_empty match
  end

  # Nobody can tell which one it is: the person links it by hand.
  def test_two_candidates_on_either_side_are_no_match
    store_cfdi('ingreso')

    assert_empty match(row(1, '2025-03-10', '-1044.00'), row(5, '2025-03-11', '-1044.00'))

    store_cfdi('ingreso', '8000-000000000001' => '8000-000000000011', 'Fecha="2025-03-10' => 'Fecha="2025-03-09')

    assert_empty match(row(1, '2025-03-10', '-1044.00'))
  end

  def test_a_document_that_a_transaction_names_is_taken
    store_cfdi('ingreso')
    File.write(File.join(@dir, 'main.beancount'), <<~BEAN)
      2025-01-01 open Assets:Bank

      2025-03-10 * "Tienda"
        cfdi: "#{UUID}"
        Assets:Bank  -1,044.00 MXN
        Expenses:Home
    BEAN

    assert_empty match(row(9, '2025-03-10', '-1044.00'))
  end

  def test_a_long_description_is_cut_at_a_word_for_the_narration
    long = 'Extensión eléctrica de uso rudo con seis contactos y protección contra sobrecargas, cable de tres metros'
    store_cfdi('ingreso', 'Jabón de manos, 500 ml' => long, %r{<cfdi:Concepto [^>]*Papel[^>]*/>} => '')

    found = match(row(1, '2025-03-10', '-1044.00'))[1]

    assert_equal long, found.text
    assert_equal 'Extensión eléctrica de uso rudo con seis contactos y protección contra…', found.narration
  end
end
