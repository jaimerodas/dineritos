# frozen_string_literal: true

require 'test_helper'
require 'rack/test'

class NetWorthPageTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  class FakeReports
    attr_reader :asked
    attr_accessor :first, :error, :extra

    def initialize
      @first = Date.today << 2
      @asked = []
    end

    def first_date = first

    def worth(at)
      raise Dineritos::Reports::Error, error if error

      @asked << at
      { 'Assets:Banco' => { 'MXN' => BigDecimal('1000.5') },
        'Assets:Investments:Bolsa:VOO' => { 'MXN' => BigDecimal('300') },
        'Assets:Investments:Bolsa:VT' => { 'MXN' => BigDecimal('200') },
        'Liabilities:Tarjeta' => { 'MXN' => BigDecimal('-100') } }.merge(extra || {})
    end

    def check = []
  end

  def app = Dineritos::App

  def setup
    @dir = enter_db_ledger
    File.write(File.join(@dir, 'config', 'accounts.yaml'), %(Banco:\n  beancount_account: "Assets:Banco"\n))
    File.write(File.join(@dir, 'main.beancount'), '')
    Dineritos::App.reports = @reports = FakeReports.new
  end

  def teardown
    leave_test_ledger
    Dineritos::App.reports = nil
  end

  def body = last_response.body

  def chart = JSON.parse(body[%r{id="chart-data">(.*?)</script>}m, 1])

  def test_the_first_level_shows_the_groups_with_the_total_of_today
    get '/patrimonio', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_equal 200, last_response.status
    assert_includes body, '<data>1,400.50</data>'
    month = "#{%w[ene feb mar abr may jun jul ago sep oct nov dic][Date.today.month - 1]} #{Date.today.year}"
    assert_includes body, %(<span class="when">#{month}</span>)
    assert_includes body, 'Todas las cantidades están en MXN.'
    assert_includes body, 'Cada mes muestra lo que había en su último día.'
    assert_equal(%w[Efectivo Inversiones Deudas], chart['bands'].map { |band| band['name'] })
    # charts.js finds Bienes by its key.
    assert_equal(%w[efectivo inversiones deudas], chart['bands'].map { |band| band['key'] })
    assert_equal Date.today.iso8601, chart['dates'].last
    assert_equal chart['dates'].size, chart['bands'].first['values'].size
    assert_includes body, %(<a href="#{LEDGER_ROOT}/patrimonio" aria-current="page">Balance general</a>)
    assert_ledger_links(body)
  end

  # The chart opens on the month where the period ends: today for a running one or none, and the
  # first month for one before the ledger.
  def test_the_period_picks_the_month_and_goes_on_to_the_other_reports
    @reports.first = Date.today << 8
    get '/patrimonio'
    last = chart['dates'].size - 1
    closed = Date.today << 3
    { closed.strftime('%Y-%m') => last - 3, Date.today.year.to_s => last, 'all' => last, 'x' => last,
      '1999' => 0 }.each do |period, place|
      get '/patrimonio', period: period

      assert_equal place, chart['picked'], period
    end

    get '/patrimonio/inversiones', period: '2026-T2'

    assert_includes body, '<a href="/patrimonio?period=2026-T2" aria-current="true">Resumen</a>'
    assert_includes body, '<a href="/reports/balance?period=2026-T2">Tabla</a>'
    assert_includes body, '<a href="/reports/income?chart=sankey&amp;period=2026-T2">Estado de resultados</a>'
    assert_includes body, '<a href="/journal?period=2026-T2">Diario</a>'
  end

  def test_the_first_level_has_the_pull_button_and_its_outcome
    get '/patrimonio', pull: 'ok'

    assert_includes body, '<input type="hidden" name="back" value="/patrimonio">'
    assert_includes body, '<p class="notice">Ledger actualizado.</p>'

    get '/patrimonio/inversiones'

    refute_includes body, 'ledger/pull'
  end

  # A group with one account has nothing to open, so it goes to its journal.
  def test_a_band_opens_its_level_or_the_journal_of_its_one_account
    get '/patrimonio'

    assert_includes body, '<a href="/patrimonio/inversiones">Inversiones</a>'
    assert_includes body, '<a href="/journal?account=Assets%3ABanco&amp;period=all">Efectivo</a>'

    get '/patrimonio/inversiones'

    assert_includes body, '<a href="/patrimonio/inversiones?account=Assets%3AInvestments%3ABolsa">Bolsa</a>'

    get '/patrimonio/inversiones?account=Assets:Investments:Bolsa', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_includes body, '/journal?account=Assets%3AInvestments%3ABolsa%3AVOO&amp;period=all'
    assert_includes body, '<data>500.00</data>'
    assert_ledger_links(body)
  end

  def test_the_title_leads_back_to_each_level
    get '/patrimonio/inversiones?account=Assets:Investments:Bolsa'

    title = body[%r{<nav class="crumbs".*?</nav>}m]
    assert_equal %w[/patrimonio /patrimonio/inversiones], title.scan(/href="([^"]+)"/).flatten
    assert_includes title, '<h2>Bolsa</h2>'
  end

  def test_a_group_or_an_account_that_is_not_there_is_404
    ['/patrimonio/nada', '/patrimonio/bienes', '/patrimonio/inversiones?account=Assets:Banco',
     '/patrimonio/inversiones?account=%3Cscript%3E', '/patrimonio/inversiones?account[]=x'].each do |path|
      get path

      assert_equal 404, last_response.status, path
    end
  end

  # The queries run again only when a file of the ledger changed.
  def test_the_months_are_kept_until_the_ledger_changes
    get '/patrimonio'
    asked = @reports.asked.size
    get '/patrimonio/inversiones'

    assert_equal asked, @reports.asked.size

    File.write(File.join(@dir, 'main.beancount'), '; otra línea')
    File.utime(Time.now + 5, Time.now + 5, File.join(@dir, 'main.beancount'))
    get '/patrimonio'

    assert_equal asked * 2, @reports.asked.size
  end

  # An answer from before an unsafe include must not show after it.
  def test_an_unsafe_ledger_is_502_even_with_an_answer_kept
    get '/patrimonio'
    File.write(File.join(@dir, 'main.beancount'), 'include "../../otro/main.beancount"')
    get '/patrimonio'

    assert_equal 502, last_response.status
    refute_includes body, '1,400.50'
  end

  def test_a_failed_query_says_why
    @reports.error = 'rledger salió con <1>'
    get '/patrimonio/inversiones'

    assert_equal 502, last_response.status
    assert_includes body, 'rledger salió con &lt;1&gt;'
    refute_includes body, 'chart-data'
  end

  def test_an_empty_ledger_says_what_to_do_next
    @reports.first = nil
    get '/patrimonio'

    assert_equal 200, last_response.status
    assert_includes body, 'El ledger no tiene movimientos.'
  end

  # One date draws no area; the list alone says it.
  def test_a_ledger_that_starts_today_has_the_list_and_no_chart
    @reports.first = Date.today
    get '/patrimonio'

    refute_includes body, 'chart-data'
    assert_includes body, '1,000.50'
  end

  def test_a_commodity_with_no_price_is_named_under_the_list
    @reports.extra = { 'Assets:Rara' => { 'XYZ' => BigDecimal('3') } }
    get '/patrimonio'

    assert_includes body, 'Sin precio en pesos, y por eso fuera de la suma: XYZ.'
  end
end
