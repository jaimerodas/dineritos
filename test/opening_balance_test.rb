# frozen_string_literal: true

require 'test_helper'
require 'stringio'

# A new account from its first statement on, as the job writes it, and what rledger says.
class OpeningBalanceTest < Minitest::Test
  include TestHelpers

  ZEUS = "Zeus:\n  beancount_account: \"Assets:Zeus\"\n"
  # {period => [rows, the printed closing balance]}: 15,000.00 at the end of September, then
  # 12,300.00 + 6,150.00 = 18,450.00, then + 15,266.90 = 33,716.90.
  PDFS = { '2609' => [[['2026-09-10', 1000]], 15_000], '2610' => [[['2026-10-05', 3450]], 18_450],
           '2611' => [[['2026-11-02', -1249.5], ['2026-11-13', 16_516.4]], 33_716.9] }.freeze

  Client = Struct.new(:payload) do
    def extract(*) = payload
  end

  def setup
    Dineritos::Log.sink = StringIO.new
    @main = File.join(enter_test_ledger, 'main.beancount')
    FileUtils.cp_r(File.join(Dineritos::NewLedger::TEMPLATE, '.'), File.dirname(@main))
    accounts(ZEUS)
    File.write(@main, "2026-12-31 open Assets:Zeus\n", mode: 'a') # the form's date: the day it was filled in
  end

  def teardown
    leave_test_ledger
    Dineritos::Log.sink = $stdout
  end

  def accounts(yaml) = File.write(Dineritos::Config.accounts_file, yaml)

  def upload(period, data = nil, account: 'Zeus', period_end: Dineritos::AccountConfig.closing(period, 31))
    rows, closing = PDFS[period]
    data ||= { 'transactions' => rows.map { |date, amount| row(date, amount) }, 'closing_balance' => closing }
    pdf = File.join(Dir.mktmpdir, 'x.pdf').tap { |path| File.write(path, '') }
    status = Dineritos::Statement.new(pdf, client: Client.new(data), s3: Struct.new(:x) { def put(*) = nil }.new,
                                           account: account, period: period, period_end: period_end,
                                           overwrite: true).process
    assert_equal Dineritos::Statement::OK, status
  end

  def row(date, amount, **extra) = { 'date' => date, 'description' => 'X', 'amount' => amount, **extra }
  def ledger = File.read(@main)
  def openings = ledger.scan(/^(\S+) \* "Saldo inicial"\n  (\S+)  (\S+) MXN/)

  def unexplained(key, period)
    balance = Dineritos::StatementBalance
    balance.unexplained(balance.json(key, period), Dineritos::Config.accounts[key])
  end

  def codes = Dineritos::Reports.check.map { |e| e[:code] }

  def test_the_first_statement_opens_the_account_and_gives_it_its_balance
    upload('2611')

    assert_equal [%w[2026-11-01 Assets:Zeus 18,450.00]], openings
    assert_includes ledger, "2026-11-01 open Assets:Zeus\n"
    assert_empty codes, 'the movements wait for Revisar, and that is no error'
    assert_equal({ 'MXN' => BigDecimal('33716.9') }, Dineritos::Reports.worth(Date.new(2026, 11, 30))['Assets:Zeus'])
  end

  def test_an_older_statement_moves_the_opening_back
    upload('2611')
    upload('2610', { 'transactions' => [row('2026-10-05', 6150)], 'closing_balance' => 18_450 })

    assert_equal [%w[2026-10-01 Assets:Zeus 12,300.00]], openings
    assert_includes ledger, "2026-10-01 open Assets:Zeus\n"
    assert_empty codes
  end

  def test_a_newer_statement_and_the_same_one_again_leave_one_opening
    upload('2610')
    upload('2611')
    2.times { upload('2610') }

    assert_equal [%w[2026-10-01 Assets:Zeus 15,000.00]], openings
    assert_empty codes
  end

  # The older statement prints no balance: the first one that prints it still says where it began.
  def test_an_older_statement_without_a_printed_balance_counts_back_from_the_next
    upload('2611')
    upload('2610', { 'transactions' => [row('2026-10-05', 6150)], 'closing_balance' => nil })

    assert_equal [%w[2026-10-01 Assets:Zeus 12,300.00]], openings
    assert_empty codes
  end

  # A missing month must show: the opening never takes the difference.
  def test_a_missing_month_fails_the_next_balance_by_what_it_moved
    upload('2611')
    upload('2609')

    assert_equal [%w[2026-09-01 Assets:Zeus 14,000.00]], openings
    assert_equal %w[E2001], codes

    upload('2610')

    assert_empty codes
  end

  # The PDF starts at 18,450.00 and the model missed a charge of 50.00: the opening does not hide it.
  def test_a_movement_that_the_model_missed_fails_the_first_balance
    data = { 'transactions' => [row('2026-11-02', 100)], 'opening_balance' => 18_450, 'closing_balance' => 18_500 }
    upload('2611', data)

    assert_equal [%w[2026-11-01 Assets:Zeus 18,450.00]], openings
    assert_equal %w[E2001], codes
    assert_equal({ 'Assets:Zeus' => BigDecimal('-50') }, unexplained('Zeus', '2611'))

    upload('2611', data.merge('transactions' => [row('2026-11-02', 100), row('2026-11-03', -50)]))
    assert_empty codes
    assert_empty unexplained('Zeus', '2611')
    upload('2610')
    assert_nil unexplained('Zeus', '2610'), 'it prints no opening balance'
  end

  def test_a_charge_from_before_the_period_opens_the_account_on_its_day
    upload('2611', { 'transactions' => [row('2026-10-28', -50)], 'closing_balance' => 100 })

    assert_equal [%w[2026-10-28 Assets:Zeus 150.00]], openings
    assert_empty codes
  end

  def test_an_account_that_the_person_already_keeps_gets_no_opening
    File.write(@main, <<~BEANCOUNT, mode: 'a')
      2026-01-01 open Assets:Caja
      2026-12-31 * "Mi saldo"
        Assets:Zeus  5.00 MXN
        Assets:Caja
    BEANCOUNT
    before = ledger
    upload('2611')

    assert_empty openings
    assert_includes ledger, before
  end

  def test_an_account_with_statements_from_before_gets_no_opening
    upload('2610')
    File.write(@main, ledger.sub(/^; Saldo inicial.*?\n\n/m, ''))
    upload('2611')
    upload('2609')

    assert_empty openings
  end

  # A reissued card: a new key on the same Beancount account.
  def test_another_key_on_the_same_account_leaves_its_opening_alone
    upload('2610')
    accounts("#{ZEUS}Zeus nueva:\n  beancount_account: \"Assets:Zeus\"\n")
    upload('2611', account: 'Zeus nueva')

    assert_equal [%w[2026-10-01 Assets:Zeus 15,000.00]], openings
    assert_empty codes
  end

  def test_each_account_of_a_multi_gets_its_own
    accounts(<<~YAML)
      Plata:
        beancount_account: "Assets:Plata:Cuenta"
        openai_prompt_type: multi
        converter_type: multi
        accounts:
          Cuenta: "Assets:Plata:Cuenta"
          Ahorro: "Assets:Plata:Ahorro"
    YAML
    File.write(@main, "2026-12-31 open Assets:Plata:Cuenta\n2026-12-31 open Assets:Plata:Ahorro MXN\n", mode: 'a')
    upload('2611', { 'transactions' => [row('2026-11-10', -40, 'account' => 'Cuenta')],
                     'closing_balances' => [{ 'account' => 'Cuenta', 'opening_amount' => 100, 'amount' => 60 },
                                            { 'account' => 'Ahorro', 'amount' => 500 }] }, account: 'Plata')

    assert_equal [%w[2026-11-01 Assets:Plata:Cuenta 100.00], %w[2026-11-01 Assets:Plata:Ahorro 500.00]], openings
    assert_empty codes
    assert_empty unexplained('Plata', '2611')
  end
end
