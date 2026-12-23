# frozen_string_literal: true

require 'test_helper'
require 'stringio'

class DollarRatesTest < Minitest::Test
  include TestHelpers

  TODAY = Date.new(2026, 12, 23)
  OPENING = "2026-08-05 * \"Compra\"\n  Assets:Broker  100.00 USD @ 17.10 MXN\n  Assets:Banco\n"
  # Banxico's shape: October ends on a Saturday, and November 2 is a holiday.
  ROWS = [%w[31/08/2026 17.0152], %w[30/09/2026 18.0731], %w[29/10/2026 18.7000], %w[30/10/2026 18.7861],
          %w[02/11/2026 N/E], %w[30/11/2026 19.7016]].freeze

  class FakeBanxico
    attr_reader :paths, :options

    def initialize(answer)
      @answer = answer
      @paths = []
    end

    def open(**options)
      @options = options
      self
    end

    def get(path)
      @paths << path
      raise @answer if @answer.is_a?(Exception)

      @answer
    end
  end

  def setup
    @dir = enter_test_ledger
    @log = StringIO.new
    Dineritos::Log.sink = @log
    @banxico = FakeBanxico.new(answer(ROWS))
  end

  def teardown
    Dineritos::Log.sink = nil
    leave_test_ledger
  end

  def answer(rows)
    rows = rows.map { |date, rate| { 'fecha' => date, 'dato' => rate } }
    { 'bmx' => { 'series' => [{ 'idSerie' => 'SF43718', 'datos' => rows }] } }
  end

  def write(name, text) = File.write(File.join(@dir, name), text)
  def read(name) = File.read(File.join(@dir, name))

  def update(token: 'secreto', today: TODAY)
    with_env('BANXICO_TOKEN' => token) do
      Dineritos::LLM::Transport.stub(:new, ->(**options) { @banxico.open(**options) }) do
        Dineritos::DollarRates.update(today: today)
      end
    end
  end

  def test_it_writes_the_closed_months_after_the_last_price_next_to_the_others
    write('main.beancount', %(#{OPENING}include "prices.beancount"\n))
    write('prices.beancount', '2026-09-30 price USD  18.0731 MXN')

    update

    assert_equal <<~PRICES, read('prices.beancount')
      2026-09-30 price USD  18.0731 MXN
      2026-10-31 price USD  18.7861 MXN
      2026-11-30 price USD  19.7016 MXN
    PRICES
    assert_equal ['/series/SF43718/datos/2026-10-21/2026-11-30'], @banxico.paths
    assert_equal 'secreto', @banxico.options[:headers]['Bmx-Token']
    assert_includes @log.string, 'Tipo de cambio: 2026-10-31 price USD  18.7861 MXN'
    refute_includes @log.string, 'secreto'
  end

  def test_a_second_run_asks_nothing
    write('main.beancount', OPENING)
    update
    before = read('main.beancount')

    update

    assert_equal before, read('main.beancount')
    assert_equal 1, @banxico.paths.size
  end

  def test_without_prices_it_starts_at_the_first_transaction_in_the_main_file
    write('main.beancount', OPENING)

    update

    assert_equal %w[2026-08-31 2026-09-30 2026-10-31 2026-11-30],
                 read('main.beancount').scan(Dineritos::DollarRates::PRICE).flatten
  end

  # The app would write the same lines on each job into a file that rledger does not read.
  def test_a_prices_file_that_nothing_includes_is_not_used
    write('main.beancount', OPENING)
    write('prices.beancount', '')

    update

    assert_empty read('prices.beancount')
    assert_includes read('main.beancount'), '2026-11-30 price USD  19.7016 MXN'
  end

  def test_a_price_on_the_30th_counts_for_a_month_of_31_days_and_one_in_mid_month_does_not
    write('main.beancount', "#{OPENING}2026-10-30 price USD  18.57 MXN\n")
    update
    refute_includes read('main.beancount'), '2026-10-31'

    write('main.beancount', "#{OPENING}2026-10-15 price USD  18.57 MXN\n")
    update
    assert_includes read('main.beancount'), '2026-10-31'
  end

  def test_the_last_day_of_the_month_waits_for_the_next_day
    write('main.beancount', "#{OPENING}2026-10-31 price USD  18.7861 MXN\n")

    update(today: Date.new(2026, 11, 30))

    assert_empty @banxico.paths
  end

  def test_no_token_or_no_dollars_asks_nothing
    write('main.beancount', OPENING)
    update(token: nil)
    write('main.beancount', "option \"operating_currency\" \"USD\"\n2026-08-05 * \"Pan\"\n  Assets:Banco  -10.00 MXN\n")
    update

    assert_empty @banxico.paths
  end

  def test_a_failure_writes_nothing_and_goes_to_the_log
    write('main.beancount', OPENING)
    failures = [Dineritos::LLM::NetworkError.new('sin red'), JSON::ParserError.new('no es JSON'), {},
                answer(ROWS.first(2))]
    failures.each do |failure|
      @banxico = FakeBanxico.new(failure)
      update
    end

    assert_equal OPENING, read('main.beancount')
    assert_equal 4, @log.string.scan('✗ Sin tipo de cambio de Banxico').size
  end

  def test_rledger_values_dollars_with_the_new_line
    write('main.beancount', "2026-01-01 open Assets:Broker\n2026-01-01 open Assets:Banco\n#{OPENING}")
    update

    out, = rledger('query', '--no-cache', '-q', '-f', 'json', File.join(@dir, 'main.beancount'),
                   "SELECT SUM(CONVERT(units(position), 'MXN', 2026-12-23)) AS m WHERE account = 'Assets:Broker'")

    assert_includes out, '1970.16'
  end
end
