# frozen_string_literal: true

require 'test_helper'
require 'fileutils'
require 'date'

class ClassifierTest < Minitest::Test
  include TestHelpers

  TODAY = Date.new(2026, 9, 5)

  class FakeClient
    attr_reader :requests

    def initialize(response)
      @response = response
      @requests = []
    end

    def extract(_path, spec)
      @requests << spec
      @response
    end
  end

  def setup_accounts(dir)
    File.write(File.join(dir, 'config', 'accounts.yaml'), <<~YAML)
      AMEX:
        beancount_account: "Liabilities:Amex"
        description: "Amex Platinum card, MXN"
      BBVA:
        beancount_account: "Assets:BBVA"
    YAML
  end

  def test_known_filename_answers_without_a_model_call
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new({})
      result = Dineritos::Classifier.new(client: client, today: TODAY).classify('AMEX 2508.pdf')

      assert_equal 'AMEX', result.account
      assert_equal '2508', result.period
      assert_empty client.requests
    end
  end

  def test_unknown_looking_filename_goes_to_the_model
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new({ 'account' => 'unknown', 'period_start' => '2026-08-01', 'period_end' => '2026-08-31' })
      Dineritos::Classifier.new(client: client, today: TODAY).classify('Foo 2508.pdf')

      refute_empty client.requests
    end
  end

  def test_request_spec_fills_enum_and_instructions
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new({ 'account' => 'AMEX', 'period_start' => '2026-08-01', 'period_end' => '2026-08-31' })
      Dineritos::Classifier.new(client: client, today: TODAY).classify('Foo.pdf')

      spec = client.requests.first
      assert_equal %w[AMEX BBVA unknown], spec['format']['schema']['properties']['account']['enum']
      assert spec['instructions'].end_with?("- AMEX: Amex Platinum card, MXN\n- BBVA: BBVA\n")
    end
  end

  # A second card of the bank, which the model takes for the first.
  def test_an_account_that_says_other_digits_is_not_the_one
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'config', 'accounts.yaml'), <<~YAML)
        BBVA tarjeta:
          beancount_account: "Liabilities:BBVA-tarjeta"
          description: Tarjeta de crédito, BBVA, termina en 1111
      YAML
      answer = { 'account' => 'BBVA tarjeta', 'issuer' => 'BBVA', 'kind' => 'credit_card',
                 'period_start' => '2026-08-01', 'period_end' => '2026-08-31' }
      { '2222' => 'unknown', '1111' => 'BBVA tarjeta', nil => 'BBVA tarjeta' }.each do |digits, account|
        client = FakeClient.new(answer.merge('last_digits' => digits))
        result = Dineritos::Classifier.new(client: client, today: TODAY).classify('Foo.pdf')

        assert_equal [account, '2608'], [result.account, result.period]
      end
    end
  end

  def test_period_is_the_month_that_holds_most_of_the_days
    { %w[2026-08-04 2026-09-03] => '2608', # AMEX closes on the 3rd
      %w[2026-08-02 2026-09-01] => '2608', # BBVA TDC closes on the 1st
      %w[2026-06-10 2026-07-09] => '2606', # Plata closes on the 9th
      %w[2026-04-23 2026-05-22] => '2605', # BBVA closes on the 22nd
      %w[2026-03-07 2026-05-06] => '2604', # a 61-day closing statement
      %w[2026-02-15 2026-03-14] => '2602' } # a tie goes to the start month
      .each { |(start, finish), period| assert_equal period, classify_period(start, finish), "#{start}..#{finish}" }
  end

  def test_result_carries_the_period_dates
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new({ 'account' => 'AMEX', 'period_start' => '2026-08-01', 'period_end' => '2026-08-31' })
      result = Dineritos::Classifier.new(client: client, today: TODAY).classify('Foo.pdf')

      assert_equal '2026-08-01', result.period_start
      assert_equal '2026-08-31', result.period_end
    end
  end

  def test_end_before_start_is_unknown_with_nil_period
    assert_unknown_period('account' => 'AMEX', 'period_start' => '2026-08-31', 'period_end' => '2026-08-01')
  end

  def test_end_in_the_future_is_unknown
    assert_unknown_period('account' => 'AMEX', 'period_start' => '2026-08-01', 'period_end' => '2026-09-06')
  end

  def test_end_25_months_old_is_unknown
    assert_unknown_period('account' => 'AMEX', 'period_start' => '2024-07-01', 'period_end' => '2024-08-05')
  end

  def test_end_exactly_today_is_accepted
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new({ 'account' => 'AMEX', 'period_start' => '2026-08-01', 'period_end' => '2026-09-05' })
      result = Dineritos::Classifier.new(client: client, today: TODAY).classify('Foo.pdf')

      assert_equal 'AMEX', result.account
      assert_equal '2608', result.period
    end
  end

  def test_unparseable_date_is_unknown_with_nil_period
    assert_unknown_period('account' => 'AMEX', 'period_start' => 'mayo 2026', 'period_end' => '2026-08-31')
  end

  def test_account_not_in_keys_with_plausible_dates_is_unknown_but_keeps_period
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new({ 'account' => 'HSBC', 'period_start' => '2026-08-01', 'period_end' => '2026-08-31' })
      result = Dineritos::Classifier.new(client: client, today: TODAY).classify('Foo.pdf')

      assert_equal 'unknown', result.account
      assert_equal '2608', result.period
    end
  end

  def test_template_prompt_is_not_mutated_across_calls
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new({ 'account' => 'AMEX', 'period_start' => '2026-08-01', 'period_end' => '2026-08-31' })
      classifier = Dineritos::Classifier.new(client: client, today: TODAY)
      classifier.classify('Foo.pdf')
      classifier.classify('Foo.pdf')

      count = client.requests.last['instructions'].scan('- AMEX:').size
      assert_equal 1, count
    end
  end

  private

  def classify_period(start, finish)
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new({ 'account' => 'AMEX', 'period_start' => start, 'period_end' => finish })
      Dineritos::Classifier.new(client: client, today: TODAY).classify('Foo.pdf').period
    end
  end

  def assert_unknown_period(response)
    with_ledger_dir do |dir|
      setup_accounts(dir)
      client = FakeClient.new(response)
      result = Dineritos::Classifier.new(client: client, today: TODAY).classify('Foo.pdf')

      assert_equal 'unknown', result.account
      assert_nil result.period
    end
  end
end
