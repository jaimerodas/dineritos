# frozen_string_literal: true

require 'test_helper'

class CardPaymentsTest < Minitest::Test
  include TestHelpers

  AWAY = Dineritos::CardPayments::AWAY
  TRANSFERS = 'Assets:Transfers'
  OTHER = Dineritos::CardPayments::OTHER
  THIS = Dineritos::CardPayments::THIS

  def setup
    enter_test_ledger
    File.write(Dineritos::Config.accounts_file, <<~YAML)
      Banco:
        beancount_account: Assets:Banco
      Ahorro:
        beancount_account: Assets:Ahorro
      Zeus:
        beancount_account: Liabilities:Zeus
      Vieja:
        beancount_account: Liabilities:Vieja
        closed: true
      Casa de bolsa:
        beancount_account: Assets:Bolsa
        converter_type: fintual
    YAML
  end

  def teardown = leave_test_ledger

  def statement(key, period, *rows)
    path = Dineritos::Config.statement_path(key, period, 'beancount')
    FileUtils.mkdir_p(File.dirname(path))
    source = Dineritos::Config.accounts[key]['beancount_account']
    File.write(path, rows.map do |date, amount, account|
      %(#{date} * "PAGO"\n  #{source}  #{amount} MXN\n  #{account}\n)
    end.join("\n"))
  end

  def account(key, written, date, amount)
    row = { date: date, amount: BigDecimal(amount), currency: 'MXN' }
    Dineritos::CardPayments.new(key).account(written, row)
  end

  def test_a_bank_offers_each_card_and_a_card_offers_itself
    assert_equal ['Pago de Zeus', OTHER], Dineritos::CardPayments.choices('Banco')
    assert_equal [THIS], Dineritos::CardPayments.choices('Zeus')
    assert_nil account('Banco', 'Expenses:Súper', '2026-11-20', '-10')
    assert_nil account('Banco', THIS, '2026-11-20', '-10')
  end

  def test_a_payment_that_no_statement_covers_is_away
    assert_equal AWAY, account('Banco', OTHER, '2026-11-20', '-3920')
    assert_equal AWAY, account('Banco', 'Pago de Zeus', '2026-11-20', '-3920'), 'no statement yet'
    statement('Zeus', '2611')

    assert_equal AWAY, account('Banco', 'Pago de Zeus', '2026-10-31', '-3920'), 'before the first one'
    assert_equal TRANSFERS, account('Banco', 'Pago de Zeus', '2026-11-01', '-3920')
    assert_equal TRANSFERS, account('Banco', 'Pago de Zeus', '2026-12-20', '-3920'), 'its statement comes next month'
    assert_equal TRANSFERS, account('Zeus', THIS, '2026-11-20', '3920')
  end

  # The bank first, or the card first: the second half goes where the first one is.
  def test_the_second_half_goes_where_the_first_one_waits
    statement('Banco', '2611', ['2026-11-20', '-3920.00', AWAY])

    assert_equal AWAY, account('Zeus', THIS, '2026-11-23', '3920')
    assert_equal TRANSFERS, account('Zeus', THIS, '2026-11-28', '3920'), 'too many days after'
    assert_equal TRANSFERS, account('Zeus', THIS, '2026-11-23', '3920.01')

    statement('Banco', '2611')
    statement('Zeus', '2611', ['2026-11-01', '3920.00', TRANSFERS])
    assert_equal TRANSFERS, account('Banco', 'Pago de Zeus', '2026-10-31', '-3920')
  end

  # A transfer of the same amount that reached another bank is not the other half of a payment.
  def test_only_a_card_has_the_other_half_of_a_payment
    statement('Ahorro', '2611', ['2026-11-20', '3920.00', TRANSFERS])

    assert_equal AWAY, account('Banco', OTHER, '2026-11-20', '-3920')
  end

  def test_a_half_that_is_taken_does_not_wait
    statement('Banco', '2611', ['2026-11-20', '-3920.00', AWAY])
    statement('Zeus', '2611', ['2026-11-21', '3920.00', AWAY])

    assert_equal TRANSFERS, account('Zeus', THIS, '2026-11-22', '3920')
  end
end
