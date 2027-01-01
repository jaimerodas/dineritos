# frozen_string_literal: true

require 'test_helper'
require 'rack/test'

# A card payment in Revisar, from the bank's statement to the card's, through rledger.
class CardPaymentsPageTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  Repo = Struct.new(:commits) do
    def commit_and_push(message) = commits << message
    def head = nil
    def origin = nil
  end

  def app = Dineritos::App

  def setup
    @dir = enter_test_ledger
    FileUtils.cp_r(File.join(Dineritos::NewLedger::TEMPLATE, '.'), @dir)
    app.repo = Repo.new([])
    app.jobs = Dineritos::Jobs.new(log_path: File.join(@dir, 'jobs.jsonl'))
    account('Banco', 'Assets:Banco', '2026-11-20', '-3,920.00')
  end

  def teardown
    app.repo = app.jobs = nil
    leave_test_ledger
  end

  # An account with one statement, whose one row is a payment that waits for Revisar.
  def account(key, beancount_account, date, amount)
    File.write(Dineritos::Config.accounts_file, "#{key}:\n  beancount_account: #{beancount_account}\n", mode: 'a')
    path = Dineritos::Config.statement_path(key, '2611', 'beancount')
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, %(#{date} * "PAGO"\n  #{beancount_account}  #{amount} MXN\n  Expenses:FIXME\n))
    lines = %(2026-01-01 open #{beancount_account}\ninclude "accounts/#{key}/#{key} 2611.beancount"\n)
    File.write(File.join(@dir, 'main.beancount'), lines, mode: 'a')
  end

  def save(key, **fields)
    path = Dineritos::Config.statement_path(key, '2611', 'beancount')
    fields = fields.transform_keys(&:to_s)
    post "/accounts/#{key}/2611/review", digest: Digest::SHA256.hexdigest(File.read(path)), choice: { '1' => fields }
  end

  def balances = Dineritos::Reports.worth(Date.new(2026, 12, 31)).transform_values { |amounts| amounts['MXN'].to_i }
  def away = Dineritos::Reports.opening('Equity:Tarjetas-sin-subir', Date.new(2027, 1, 1), Date.new(2027, 1, 1))

  def test_the_two_halves_of_a_payment_cancel_out_when_the_card_arrives
    get '/accounts/Banco/2611/review'
    assert_includes last_response.body, '<option value="Pago de una tarjeta sin subir">'
    save 'Banco', account: 'Pago de una tarjeta sin subir'

    assert_equal 303, last_response.status, last_response.body
    assert_empty Dineritos::Reports.check
    assert_equal({ 'Assets:Banco' => -3920 }, balances)
    assert_equal 3920, away['MXN']

    account('Zeus', 'Liabilities:Zeus', '2026-11-22', '3,920.00')
    save 'Zeus', account: 'Pago de esta tarjeta'

    assert_equal 303, last_response.status, last_response.body
    assert_empty Dineritos::Reports.check
    assert_equal({ 'Assets:Banco' => -3920, 'Liabilities:Zeus' => 3920 }, balances)
    assert_equal 0, away['MXN'].to_i
  end

  def test_a_payment_without_its_card_makes_no_rule
    save 'Banco', account: 'Pago de una tarjeta sin subir', rule: '1', pattern: 'PAGO'

    assert_equal 422, last_response.status
    assert_includes last_response.body, '«Siempre» no sirve en este pago'
    refute_includes File.read(File.join(@dir, 'main.beancount')), 'Equity:Tarjetas-sin-subir'
  end

  def test_a_payment_to_a_card_of_the_ledger_can_be_a_rule
    account('Zeus', 'Liabilities:Zeus', '2026-11-22', '3,920.00')
    save 'Banco', account: 'Pago de Zeus', rule: '1', pattern: 'PAGO'

    assert_equal 303, last_response.status, last_response.body
    assert_includes File.read(Dineritos::Config.rules_path('Banco')), 'account: Assets:Transfers'
    assert_equal 3920, balances['Assets:Transfers'], 'on its way until the statement of the card is done'
  end
end
