# frozen_string_literal: true

require 'test_helper'
require 'rack/test'

class ReportsPageTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  class FakeReports
    attr_reader :calls, :checks
    attr_accessor :error, :opening_error

    def initialize
      @calls = []
    end

    # Set by a test: a ledger with no entries at all.
    attr_accessor :empty

    def first_date
      raise Dineritos::Reports::Error, error if error

      Date.new(2024, 12, 1) unless empty
    end

    def income(from, to, mxn: true)
      @calls << [:income, from, to, mxn]
      raise Dineritos::Reports::Error, error if error
      return {} if empty

      { 'Income:Salary' => { 'MXN' => BigDecimal('-1500') },
        'Expenses:Food:Tacos' => { 'MXN' => BigDecimal('100.5') },
        'Expenses:Fees' => { 'USD' => BigDecimal('3') } }
    end

    def balance(at, mxn: true)
      @calls << [:balance, at, mxn]
      raise Dineritos::Reports::Error, error if error
      return {} if empty

      { 'Assets:Bank' => { 'MXN' => BigDecimal('1100') },
        'Liabilities:Card' => { 'MXN' => BigDecimal('-250') },
        'Equity:Opening-Balances' => { 'MXN' => BigDecimal('-1000') },
        Dineritos::Reports::EARNINGS => { 'MXN' => BigDecimal('-150') },
        Dineritos::Reports::UNREALIZED => { 'MXN' => BigDecimal('-40') },
        Dineritos::Reports::CONVERSIONS => { 'MXN' => BigDecimal('-10') } }
    end

    # Set by a test: the journal's transactions in ledger order, instead of JOURNAL.
    attr_writer :rows

    def journal(prefix, from, to, mxn: true, ids: nil)
      @calls << [:journal, prefix, from, to, mxn]
      raise Dineritos::Reports::Error, error if error
      return [] if empty

      txns = transactions(prefix)
      ids ? txns.select { |tx| ids.include?(tx[:id]) } : txns
    end

    # The contract: one entry per transaction, only its matched postings.
    def journal_index(prefix, from, to, mxn: true, text: nil)
      @calls << [:journal_index, prefix, from, to, mxn, text]
      raise Dineritos::Reports::Error, error if error
      return [] if empty

      transactions(prefix).map do |tx|
        tx.slice(:id, :date, :payee).merge(postings: tx[:postings].select { |p| p[:matched] })
      end
    end

    # Ids by position, as rledger numbers them in ledger order, so a test's copies stay distinct.
    def transactions(prefix)
      txns = @rows || JOURNAL.map { |tx| tx.merge(postings: postings_for(tx, prefix)) }
                             .select { |tx| prefix.empty? || tx[:postings].first[:matched] }
      txns.each_with_index.map { |tx, i| tx.merge(id: i) }
    end

    # The balance before the period, in the ledger's sign: a card owes 250, so it reads -250.
    def opening(prefix, from, to, mxn: true)
      @calls << [:opening, prefix, from, to, mxn]
      raise Dineritos::Reports::Error, opening_error if opening_error

      { 'MXN' => BigDecimal('-250') }
    end

    # Set by a test: the balance assertions shown. Unset means none, like a
    # period with no balance directives.
    attr_writer :balance_rows

    def balances(prefix, from, to)
      @calls << [:balances, prefix, from, to]
      raise Dineritos::Reports::Error, error if error
      return [] if empty

      (@balance_rows || []).select { |b| matched?(b, prefix) }
    end

    # The contract: matched postings flagged and sorted first.
    def postings_for(txn, prefix)
      txn[:postings].map { |p| p.merge(matched: matched?(p, prefix)) }.sort_by { |p| p[:matched] ? 0 : 1 }
    end

    def matched?(posting, prefix)
      !prefix.empty? && (posting[:account] == prefix || posting[:account].start_with?("#{prefix}:"))
    end

    # What the check finds. Set by the test: a list ([] means clean), or a lambda
    # that reads the ledger, as rledger does, for a save that checks before and after
    # its write. Counted apart from `calls`: every page's menu may run it too.
    attr_accessor :check_errors

    def check
      @checks = checks.to_i + 1
      (check_errors.respond_to?(:call) ? check_errors.call : check_errors) || []
    end

    JOURNAL = [
      { date: Date.new(2026, 7, 5), flag: '*', payee: 'AMAZON', narration: 'compra',
        file: 'accounts/AMEX/AMEX 2607.beancount', line: 12,
        postings: [{ account: 'Liabilities:AMEX', amount: { 'MXN' => BigDecimal('-150.00') } },
                   { account: 'Expenses:Compras', amount: { 'MXN' => BigDecimal('150.00') } }] },
      { date: Date.new(2026, 7, 20), flag: '!', payee: nil, narration: 'Nómina',
        file: 'transactions.beancount', line: 3,
        postings: [{ account: 'Income:Salary', amount: { 'MXN' => BigDecimal('-30000.00') } },
                   { account: 'Assets:BBVA', amount: { 'MXN' => BigDecimal('25000.00') } },
                   { account: 'Expenses:Taxes', amount: { 'MXN' => BigDecimal('5000.00') } }] }
    ].freeze
  end

  class FakeRepo
    attr_accessor :pulls, :error, :messages

    def initialize
      @pulls = 0
      @messages = []
    end

    def head
      { date: '2026-09-09', subject: 'Payee American Express' }
    end

    def pull
      @pulls += 1
      raise Dineritos::LedgerRepo::Error, error if error
    end

    def commit_and_push(message)
      raise Dineritos::LedgerRepo::Error, error if error

      @messages << message
    end
  end

  # The journal fixtures name files under /data/ledger; the page only turns
  # those into relative paths, so the directory need not exist.
  def setup
    @reports = FakeReports.new
    @repo = FakeRepo.new
    Dineritos::App.reports = @reports
    Dineritos::App.repo = @repo
    Dineritos::Ledger.current = Dineritos::Ledger.new(id: 'test', owner_id: 1, name: 'Prueba',
                                                      main_file: 'main.beancount', pdf_prefix: 'frijolero',
                                                      dir: '/data', repo_dir: '/data/ledger')
  end

  def teardown
    Dineritos::App.reports = nil
    Dineritos::App.repo = nil
    Dineritos::Ledger.current = nil
  end

  def app
    Dineritos::App
  end

  # /data/ledger has no accounts.yaml in these tests, so the ledger has no accounts.
  def test_an_empty_ledger_says_to_add_the_first_account_on_every_report_page
    @reports.empty = true

    %w[/reports/income /reports/balance /journal].each do |path|
      get path

      assert_equal 200, last_response.status, path
      assert_includes last_response.body,
                      'El ledger está vacío. <a href="/accounts/new">Da de alta la primera cuenta.</a>', path
      refute_includes last_response.body, 'Sin movimientos.', path
    end
  end

  def test_an_empty_ledger_with_an_account_says_to_upload_a_statement
    @reports.empty = true
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'config', 'accounts.yaml'), "AMEX:\n  beancount_account: Liabilities:AMEX\n")

      get '/reports/income'

      assert_includes last_response.body,
                      'El ledger no tiene movimientos. <a href="/upload">Sube un estado de cuenta.</a>'
    end
  end

  def test_an_empty_ledger_keeps_every_title_row_at_zero
    @reports.empty = true

    get '/reports/income'

    assert_equal 200, last_response.status
    ['Ingresos', 'Gastos', 'Utilidad neta'].each do |title|
      zero = %r{<th scope="row">#{title}</th>\s*<td class="amount" data-label="MXN">0\.00</td>}

      assert_match zero, last_response.body, title
    end
    refute_includes last_response.body[%r{<main>.*</main>}m], 'Cuenta', 'an empty table has no column headers to sort'
  end

  def test_an_empty_ledger_has_no_guide_when_a_query_fails
    @reports.empty = true
    @reports.error = 'rledger: boom'

    get '/reports/balance'

    assert_equal 502, last_response.status
    refute_includes last_response.body, 'El ledger está vacío'
  end

  def test_reports_redirects_to_the_income_statement
    get '/reports'

    assert_equal 302, last_response.status
    assert_equal '/reports/income', URI(last_response.location).path
  end

  def test_income_defaults_to_the_current_year
    get '/reports/income'

    today = Date.today
    assert_equal [[:income, Date.new(today.year, 1, 1), Date.new(today.year, 12, 31), true]], @reports.calls
    assert_includes last_response.body, '<h1>Estado de resultados</h1>'
  end

  def test_income_takes_the_period_from_the_query
    get '/reports/income', period: '2025-T2'

    assert_equal [[:income, Date.new(2025, 4, 1), Date.new(2025, 6, 30), true]], @reports.calls
    assert_includes last_response.body, '<option value="2025-T2" selected>T2 2025</option>'
  end

  def test_a_bad_period_falls_back_to_the_current_year
    get '/reports/income', period: '2025-13'

    assert_equal Date.new(Date.today.year, 1, 1), @reports.calls.first[1]
  end

  def test_toolbar_switches_resolution_from_the_same_anchor_and_steps_periods
    get '/reports/income', period: '2025-05'
    body = last_response.body

    assert_includes body, '<a href="/reports/income?period=2025-T2">Trimestre</a>'
    assert_includes body, '<a href="/reports/income?period=2025">Año</a>'
    assert_includes body, '<a href="/reports/income?period=all">Todo</a>'
    assert_includes body, '<a href="/reports/income?period=2025-05" aria-current="true">Mes</a>'
    assert_includes body, '<a href="/reports/income?period=2025-04" aria-label="Anterior">'
    assert_includes body, '<a href="/reports/income?period=2025-06" aria-label="Siguiente">'
    assert_includes body, '<a href="/reports/balance?period=2025-05">Balance general</a>'
    assert_includes body, '<option value="2024-12">diciembre 2024</option>'
  end

  def test_reports_convert_to_mxn_by_default_and_show_the_toggle
    get '/reports/income', period: '2025-05'
    body = last_response.body

    assert_includes body, '<a href="/reports/income?period=2025-05" aria-current="true">MXN</a>'
    assert_includes body, '<a href="/reports/income?period=2025-05&amp;mxn=0">Por moneda</a>'
    refute_includes body, 'name="mxn"'
  end

  def test_mxn_0_keeps_the_original_currencies_and_carries_through_the_toolbar
    get '/reports/balance', period: '2025-05', mxn: '0'
    body = last_response.body

    assert_equal [[:balance, Date.new(2025, 5, 31), false]], @reports.calls
    assert_includes body, '<a href="/reports/balance?period=2025-05&amp;mxn=0" aria-current="true">Por moneda</a>'
    assert_includes body, '<a href="/reports/balance?period=2025-05">MXN</a>'
    assert_includes body, '<a href="/reports/income?period=2025-05&amp;mxn=0">Estado de resultados</a>'
    assert_includes body, '<a href="/reports/balance?period=2025-T2&amp;mxn=0">Trimestre</a>'
    assert_includes body, '<a href="/reports/balance?period=2025-04&amp;mxn=0" aria-label="Anterior">'
    assert_includes body, '<input type="hidden" name="mxn" value="0">'
  end

  def test_toolbar_greys_the_arrow_past_the_ledger_bounds
    get '/reports/income', period: 'all'

    refute_includes last_response.body, 'aria-label="Anterior"'
    assert_equal [[:income, Date.new(2024, 12, 1), Date.today, true]], @reports.calls
  end

  def test_income_shows_income_as_positive_and_the_net
    get '/reports/income'
    body = last_response.body

    assert_equal 200, last_response.status
    assert_includes body, '<title>Estado de resultados</title>'
    assert_includes body, 'style="--depth: 0">Salary</th>'
    assert_includes body, %(<a href="/journal?account=Income%3ASalary&amp;period=#{Date.today.year}">1,500.00</a>)
    assert_includes body, 'style="--depth: 1">Tacos</th>'
    assert_match(%r{<th scope="row">Utilidad neta</th>\s*<td class="amount" data-label="MXN">1,399.50</td>}, body)
    assert_includes body, '<td class="amount" data-label="USD">-3.00</td>'
  end

  def test_income_folds_parents_and_hides_the_deeper_rows
    get '/reports/income'
    body = last_response.body

    assert_includes body, '<tr data-account="Expenses:Food" data-depth="1" class="total">'
    assert_includes body, '<button type="button" class="fold" aria-expanded="false">Food</button></th>'
    assert_includes body, '<tr data-account="Expenses:Food:Tacos" data-depth="2" hidden>'
    assert_includes body, '<tr data-account="Expenses:Fees" data-depth="1">'
    assert_includes body, '<script src="/reports.js" defer></script>'
  end

  def test_balance_defaults_to_today_and_shows_liabilities_positive
    get '/reports/balance'
    body = last_response.body

    assert_equal [[:balance, Date.today, true]], @reports.calls
    assert_includes body, '<title>Balance general</title>'
    assert_includes body, "al #{Date.today.iso8601}"
    assert_includes body, %(<a href="/journal?account=Liabilities%3ACard&amp;period=#{Date.today.year}">250.00</a>)
    assert_match %r{Utilidades-acumuladas</th>\s*<td class="amount" data-label="MXN">150.00</td>}, body
    assert_match(%r{<th scope="row">Patrimonio neto</th>\s*<td class="amount" data-label="MXN">850.00</td>}, body)
  end

  def test_balance_is_a_snapshot_at_the_end_of_a_closed_period
    get '/reports/balance', period: '2025-T2'

    assert_equal [[:balance, Date.new(2025, 6, 30), true]], @reports.calls
    refute_includes last_response.body, 'al 2025'
  end

  def test_report_error_renders_the_message_with_502
    @reports.error = 'error: file not found'
    get '/reports/balance'

    assert_equal 502, last_response.status
    assert_includes last_response.body, '<p class="error" role="alert">error: file not found</p>'
  end

  def test_report_shows_the_ledger_head_and_a_pull_button
    get '/reports/balance'
    body = last_response.body

    assert_includes body, '<span class="note" title="Payee American Express">Datos actualizados al 2026-09-09</span>'
    assert_includes body, '<form method="post" action="/ledger/pull"'
    assert_includes body, '<input type="hidden" name="back" value="/reports/balance">'
  end

  def test_pull_returns_to_the_report_with_a_notice
    post '/ledger/pull', back: '/reports/balance'

    assert_equal 1, @repo.pulls
    assert_equal '/reports/balance?pull=ok', URI(last_response.location).request_uri

    get '/reports/balance', pull: 'ok'

    assert_includes last_response.body, '<p class="notice">Ledger actualizado.</p>'
  end

  def test_pull_failure_shows_the_git_error
    @repo.error = 'git pull: CONFLICT'
    post '/ledger/pull', back: '/evil'

    assert_equal '/reports/income?pull=git+pull%3A+CONFLICT', URI(last_response.location).request_uri

    get '/reports/income', pull: 'git pull: CONFLICT'

    assert_includes last_response.body, '<p class="error" role="alert">git pull: CONFLICT</p>'
  end

  def test_menu_marks_the_report_and_only_the_balance_sheet_leads_to_patrimonio
    get '/reports/income'
    assert_includes last_response.body, '<a href="/reports/income" aria-current="page">Estado de resultados</a>'
    refute_includes last_response.body, 'href="/patrimonio"'

    get '/reports/balance'
    assert_includes last_response.body, '<a href="/reports/balance" aria-current="page">Balance general</a>'
    assert_includes last_response.body, '<a href="/patrimonio">Patrimonio</a>'
  end

  # The menu keeps the period and the currency between the reports, and nothing of another page.
  def test_the_menu_keeps_the_period_between_the_reports_and_the_journal
    get '/journal', period: '2025-05', account: 'Expenses', mxn: '0'
    assert_includes last_response.body, '<a href="/reports/income?period=2025-05&amp;mxn=0">Estado de resultados</a>'
    assert_includes last_response.body, '<a href="/journal?period=2025-05&amp;mxn=0" aria-current="page">Diario</a>'
    assert_includes last_response.body, '<a href="/facturas">Facturas</a>'

    get '/files', period: '2025'
    assert_includes last_response.body, '<a href="/reports/income">Estado de resultados</a>'
  end

  def test_the_period_in_the_menu_is_escaped
    get '/reports/income', period: '"><script>'

    assert_includes last_response.body, '<a href="/journal?period=%22%3E%3Cscript%3E">Diario</a>'
  end

  def test_the_journal_has_its_name_and_no_views
    get '/journal'
    assert_includes last_response.body, '<h1>Diario</h1>'
  end

  def test_the_journal_tab_is_titled_by_its_account
    get '/journal', account: 'Expenses:Taxes'
    assert_includes last_response.body, '<title>Expenses:Taxes · Diario</title>'

    get '/journal'
    assert_includes last_response.body, '<title>Diario</title>'
  end

  def test_journal_entry_is_payee_colon_narration_then_one_line_per_posting
    get '/journal'
    body = last_response.body

    assert_includes body, '<span class="line"><strong>AMAZON</strong>: compra</span>'
    assert_includes body, '<span class="line">Nómina <span class="flag">!</span></span>'
    assert_includes body, '<li><code>Assets:BBVA</code><data value="25000.0">25,000.00 MXN</data></li>'.sub(
      'Assets:BBVA', '<a href="/journal?account=Assets&amp;period=2026">Assets</a>:<wbr>' \
                     '<a href="/journal?account=Assets%3ABBVA&amp;period=2026">BBVA</a>'
    )
    assert_includes body, '5,000.00 MXN'
  end

  def test_each_segment_of_an_account_links_to_that_prefix_in_the_same_period
    get '/journal', account: 'Expenses:Taxes', period: '2026-07', mxn: '0'
    body = last_response.body

    assert_includes body, '<a href="/journal?account=Expenses&amp;period=2026-07&amp;mxn=0">Expenses</a>:<wbr>' \
                          '<a href="/journal?account=Expenses%3ATaxes&amp;period=2026-07&amp;mxn=0">Taxes</a>'
    assert_includes body,
                    '<h2 class="account"><a href="/journal?account=Expenses&amp;period=2026-07&amp;mxn=0">Expenses</a>:'
  end

  def test_journal_postings_are_folded_behind_the_summary
    get '/journal', account: 'Income:Salary'

    assert_match(%r{<details class="entry">\s*<summary class="head">.*Nómina.*</summary>\s*<ul class="postings">}m,
                 last_response.body)
  end

  def test_journal_lists_the_matched_postings_first_and_muted_with_the_ledger_sign
    get '/journal', account: 'Income:Salary'

    assert_match(/>Salary<.*>Taxes</m, last_response.body)
    assert_match(%r{class="matched"><code><a [^>]*>Income</a>:<wbr><a [^>]*>Salary</a></code><data value="-30000.0">},
                 last_response.body)
  end

  # Positive when the person's net worth goes up: income is positive, and a charge is negative
  # on its card and on its expense account. The color follows the sign.
  def test_journal_headline_is_the_matched_sum_in_the_sign_of_the_persons_money
    get '/journal', account: 'Income:Salary'
    assert_includes last_response.body,
                    '<span class="sum"><data class="credit" value="30000.0">30,000.00 MXN</data></span>'

    get '/journal', account: 'Liabilities:AMEX'
    assert_includes last_response.body, '<span class="sum"><data class="debit" value="-150.0">-150.00 MXN</data></span>'

    get '/journal', account: 'Expenses:Compras'
    assert_includes last_response.body, '<span class="sum"><data class="debit" value="-150.0">-150.00 MXN</data></span>'

    get '/journal', account: 'Assets:BBVA'
    assert_includes last_response.body,
                    '<span class="sum"><data class="credit" value="25000.0">25,000.00 MXN</data></span>'
  end

  # The postings are the ledger's own numbers: no color, and the sign of the file.
  def test_journal_postings_have_no_color
    get '/journal', account: 'Expenses:Compras'

    assert_match(%r{class="matched"><code>.*?Compras</a></code><data value="150.0">150.00 MXN</data>},
                 last_response.body)
    assert_match(%r{<li><code>.*?AMEX</a></code><data value="-150.0">-150.00 MXN</data>}, last_response.body)
  end

  # The bank's description is under the postings only when a rule or an edit replaced the narration.
  def test_journal_shows_the_original_description_under_the_postings_when_there_is_one
    rows = @reports.journal('', nil, nil)
    @reports.rows = [rows.first.merge(original: 'AMZN MKTP MX RFCANE140618P37 /REF1'), rows.last]
    get '/journal'

    body = last_response.body
    assert_match(%r{</ul>\s*<p class="original">AMZN MKTP MX RFCANE140618P37 /REF1</p>}, body)
    assert_equal 1, body.scan('class="original"').size
  end

  # A transaction that names a tax document shows it under its postings. This ledger has no
  # such document, so the UUID is text.
  def test_journal_shows_the_tax_documents_of_a_transaction
    with_ledger_dir do
      rows = @reports.journal('', nil, nil)
      @reports.rows = [rows.first.merge(cfdi: 'AAAAAAAA-0000-4000-8000-000000000009'), rows.last]
      get '/journal'
    end

    body = last_response.body
    assert_includes body, '<p class="invoices">Factura: aaaaaaaa-0000-4000-8000-000000000009</p>'
    assert_equal 1, body.scan('class="invoices"').size
  end

  # A narration that is still the bank's shows whole, its RFC and /REF part muted. Only a row
  # of a statement file is the bank's: a hand entry with "; " in it stays as it is.
  def test_journal_mutes_the_tail_of_a_bank_narration_only_in_a_statement_file
    rows = @reports.journal('', nil, nil)
    @reports.rows = [rows.first.merge(narration: 'BAKERS DEL VALLE RFCPAB190328KM7 /REF03'),
                     rows.last.merge(narration: 'Nómina; con bono')]
    get '/journal'

    body = last_response.body
    assert_includes body, '<strong>AMAZON</strong>: BAKERS DEL VALLE <span class="tail">RFCPAB190328KM7 /REF03</span>'
    assert_includes body, '<span class="line">Nómina; con bono <span class="flag">!</span></span>'
    refute_includes body, 'class="original"'
  end

  def test_journal_marks_a_row_with_no_account_yet
    rows = @reports.journal('', nil, nil)
    fixme = rows.first[:postings].map { |p| p.merge(account: p[:account].sub('Expenses:Compras', 'Expenses:FIXME')) }
    @reports.rows = [rows.first.merge(postings: fixme), rows.last]
    get '/journal'

    assert_equal 1, last_response.body.scan('<span class="status missing">sin clasificar</span>').size
    refute_includes last_response.body, 'Hacer regla'
  end

  def test_journal_without_an_account_has_no_headline_and_no_total
    get '/journal'
    body = last_response.body

    assert_includes body, '<p class="net"><span class="count">2 movimientos</span></p>'
    refute_includes body, 'class="sum"'
    refute_includes body, 'class="matched"'
  end

  def test_journal_filter_does_not_follow_the_links_to_the_reports
    get '/journal?account=Income:Dividends&period=2025-05&q=x'

    assert_includes last_response.body, '<a href="/reports/balance?period=2025-05">Balance general</a>'
  end

  def test_report_amount_links_ignore_a_stray_account_param
    get '/reports/income?period=2025-05&account=Income:Dividends'

    assert_includes last_response.body, '<a href="/journal?account=Expenses%3AFood&amp;period=2025-05">100.50</a>'
  end

  def test_journal_currency_tabs_keep_the_filter
    get '/journal?account=Expenses:Food&period=2025-05&q=uber'

    body = last_response.body
    filter = 'account=Expenses%3AFood&amp;q=uber'
    assert_includes body, %(<a href="/journal?period=2025-05&amp;#{filter}" aria-current="true">MXN</a>)
    assert_includes body, %(<a href="/journal?period=2025-05&amp;mxn=0&amp;#{filter}">Por moneda</a>)
  end

  def test_journal_shows_the_movement_count_and_total_per_currency
    get '/journal', account: 'Expenses'

    assert_includes last_response.body, '<span class="count">2 movimientos</span>' \
                                        '<data class="debit" value="-5150.0">-5,150.00 MXN</data>'
    assert_match(%r{<hgroup>\s*<h2 class="account">.*?</h2>\s*<p class="net">.*?</p>\s*</hgroup>\s*<form}m,
                 last_response.body)
  end

  def test_journal_total_of_zero_shows_zero_not_a_bare_currency
    rows = @reports.journal('Expenses', nil, nil)
    rows.first[:postings] = [{ account: 'Expenses:Compras', amount: { 'MXN' => BigDecimal('-150') }, matched: true },
                             { account: 'Expenses:Compras', amount: { 'MXN' => BigDecimal('150') }, matched: true }]
    @reports.rows = [rows.first]
    get '/journal', account: 'Expenses'

    assert_includes last_response.body, '<data value="0.0">0.00 MXN</data>'
  end

  # 450 compras of 150 on one day, n0 to n449 in ledger order: three pages, the last with 50.
  # Newest first reverses the day, so page 1 starts at n449.
  def journal_rows_on_three_pages
    first = @reports.journal('Expenses', nil, nil).first
    @reports.rows = Array.new(450) { |i| first.merge(narration: "n#{i}") }
  end

  def shown(body) = body.scan(%r{</strong>: (n\d+)<}).flatten

  def test_journal_shows_two_hundred_transactions_per_page
    journal_rows_on_three_pages
    get '/journal', account: 'Expenses'

    assert_equal 449.downto(250).map { |i| "n#{i}" }, shown(last_response.body)
  end

  def test_journal_page_param_shows_that_slice_of_the_order
    journal_rows_on_three_pages
    get '/journal', account: 'Expenses', page: '3'

    assert_equal 49.downto(0).map { |i| "n#{i}" }, shown(last_response.body)
  end

  def test_journal_count_and_total_cover_every_page
    journal_rows_on_three_pages
    get '/journal', account: 'Expenses', page: '2'

    assert_includes last_response.body, '<span class="count">450 movimientos</span>'
    assert_includes last_response.body, '<data class="debit" value="-67500.0">-67,500.00 MXN</data>'
  end

  def test_journal_chart_covers_every_page
    journal_rows_on_three_pages
    get '/journal', account: 'Expenses', chart: 'history'

    json = last_response.body[%r{<script type="application/json" id="chart-data">(.*?)</script>}m, 1]
    assert_equal 450, JSON.parse(json)['postings'].size
  end

  def test_journal_fetches_only_the_transactions_of_the_page
    journal_rows_on_three_pages
    seen = nil
    fake = @reports
    real = fake.method(:journal)
    fake.define_singleton_method(:journal) { |*args, **kw| (seen = kw[:ids]) && real.call(*args, **kw) }
    get '/journal', account: 'Expenses', page: '3'

    assert_equal 49.downto(0).to_a, seen
  end

  def test_journal_page_links_keep_the_filter_and_the_sort
    journal_rows_on_three_pages
    get '/journal', account: 'Expenses', q: 'n', sort: 'date-asc', page: '2'
    period = "period=#{Date.today.year}"
    nav = last_response.body[%r{<nav class="pages".*?</nav>}m]

    assert_includes nav, %(href="/journal?#{period}&amp;account=Expenses&amp;q=n&amp;sort=date-asc" rel="prev")
    assert_includes nav,
                    %(href="/journal?#{period}&amp;account=Expenses&amp;q=n&amp;sort=date-asc&amp;page=3" rel="next")
    assert_includes nav, 'Página 2 de 3'
  end

  def test_journal_first_and_last_pages_link_only_one_way
    journal_rows_on_three_pages
    get '/journal', account: 'Expenses'
    refute_includes last_response.body, 'rel="prev"'
    assert_includes last_response.body, 'rel="next"'

    get '/journal', account: 'Expenses', page: '3'
    assert_includes last_response.body, 'rel="prev"'
    refute_includes last_response.body, 'rel="next"'
  end

  def test_journal_one_page_has_no_page_links
    get '/journal', account: 'Expenses'

    refute_includes last_response.body, 'class="pages"'
  end

  def test_journal_page_out_of_range_or_not_a_number_clamps
    journal_rows_on_three_pages
    get '/journal', account: 'Expenses', page: '99'
    assert_equal 'n49', shown(last_response.body).first

    get '/journal', account: 'Expenses', page: 'x'
    assert_equal 'n449', shown(last_response.body).first
  end

  def test_journal_count_has_a_thousands_separator
    rows = @reports.journal('Expenses', nil, nil)
    @reports.rows = rows * 1000
    get '/journal', account: 'Expenses'

    assert_includes last_response.body, '<span class="count">2,000 movimientos</span>'
  end

  # A balance dated the same day as the account's only transaction (compra, 2026-07-05).
  def with_amex_balance
    @reports.balance_rows = [{ date: Date.new(2026, 7, 5), account: 'Liabilities:AMEX',
                               amount: { 'MXN' => BigDecimal('-150.00') },
                               file: 'accounts/AMEX/AMEX 2607.beancount', line: 1 }]
  end

  def test_balance_rows_appear_with_an_account_and_a_date_sort
    with_amex_balance
    get '/journal', account: 'Liabilities:AMEX'

    assert_includes last_response.body, '<span class="status ok">Saldo</span>'
    assert_match %r{<li class="balance">.*<data value="-150.0">-150.00 MXN</data>\s*</li>}m, last_response.body
    assert_includes @reports.calls,
                    [:balances, 'Liabilities:AMEX', Date.new(Date.today.year, 1, 1), Date.new(Date.today.year, 12, 31)]
  end

  def test_balance_rows_are_absent_without_an_account_with_a_search_or_with_an_amount_sort
    with_amex_balance

    get '/journal'
    refute_includes last_response.body, '<li class="balance'
    refute_includes @reports.calls.map(&:first), :balances

    get '/journal', account: 'Liabilities:AMEX', q: 'amazon'
    refute_includes last_response.body, '<li class="balance'

    get '/journal', account: 'Liabilities:AMEX', sort: 'amount-desc'
    refute_includes last_response.body, '<li class="balance'
  end

  def ledger_list(body) = body[%r{<ol class="ledger">.*?</ol>}m]

  def test_balance_sits_before_its_day_in_date_asc_and_after_it_in_date_desc
    with_amex_balance

    get '/journal', account: 'Liabilities:AMEX', sort: 'date-asc'
    list = ledger_list(last_response.body)
    assert_operator list.index('<li class="balance'), :<, list.index('compra')

    get '/journal', account: 'Liabilities:AMEX'
    list = ledger_list(last_response.body)
    assert_operator list.index('compra'), :<, list.index('<li class="balance')
  end

  def test_balances_do_not_change_the_count_or_the_total
    @reports.balance_rows = [{ date: Date.new(2026, 7, 5), account: 'Expenses',
                               amount: { 'MXN' => BigDecimal('99999') }, file: nil, line: nil }]
    get '/journal', account: 'Expenses'

    assert_includes last_response.body, '<span class="count">2 movimientos</span>' \
                                        '<data class="debit" value="-5150.0">-5,150.00 MXN</data>'
  end

  # `count` rows, one per day from 2026-01-01: with 250, page 1 (desc) holds the 200
  # newest, page 2 the 50 oldest. One balance lands inside each page, one after the
  # newest day and one before the oldest, so both boundary pages take one extra.
  def journal_rows_across_many_dates(count)
    first = @reports.journal('Expenses', nil, nil).first
    @reports.rows = Array.new(count) { |i| first.merge(narration: "n#{i}", date: Date.new(2026, 1, 1) + i) }
  end

  def test_balances_split_across_pages_by_date
    journal_rows_across_many_dates(250)
    @reports.balance_rows = [
      { date: Date.new(2026, 1, 1) + 260, account: 'Expenses', amount: { 'MXN' => BigDecimal('10') },
        file: nil, line: nil },
      { date: Date.new(2026, 1, 1) + 120, account: 'Expenses', amount: { 'MXN' => BigDecimal('20') },
        file: nil, line: nil },
      { date: Date.new(2026, 1, 1) + 20, account: 'Expenses', amount: { 'MXN' => BigDecimal('30') },
        file: nil, line: nil },
      { date: Date.new(2026, 1, 1) - 5, account: 'Expenses', amount: { 'MXN' => BigDecimal('40') },
        file: nil, line: nil }
    ]

    get '/journal', account: 'Expenses'
    page1 = ledger_list(last_response.body)

    get '/journal', account: 'Expenses', page: '2'
    page2 = ledger_list(last_response.body)

    assert_equal 2, page1.scan('<li class="balance').size
    assert_equal 2, page2.scan('<li class="balance').size
    assert_includes page1, '10.00 MXN'
    assert_includes page1, '20.00 MXN'
    assert_includes page2, '30.00 MXN'
    assert_includes page2, '40.00 MXN'
  end

  # `count` compras on Liabilities:AMEX, one a day from 2026-01-01, each one 150 more owed.
  def amex_rows(count)
    compra = @reports.journal('Liabilities:AMEX', nil, nil).first
    @reports.rows = Array.new(count) { |i| compra.merge(narration: "n#{i}", date: Date.new(2026, 1, 1) + i) }
  end

  def running(body) = body.scan(%r{<span class="running" data-label="Saldo"><data [^>]*>([^<]*)</data></span>}).flatten

  # The fake opens AMEX at 250 owed. A debt reads negative, as each charge does.
  def test_balance_column_adds_each_transaction_to_the_opening_in_the_sign_of_the_rows
    amex_rows(3)

    get '/journal', account: 'Liabilities:AMEX'
    assert_equal ['-700.00 MXN', '-550.00 MXN', '-400.00 MXN'], running(last_response.body)
    assert_includes last_response.body, '<span class="running">Saldo</span>'
    # One grid for the header and the rows, so the columns fit the widest figure.
    assert_match %r{<div class="with-running">\s*<p class="order">.*</ol>\s*</div>}m, last_response.body

    get '/journal', account: 'Liabilities:AMEX', sort: 'date-asc'
    assert_equal ['-400.00 MXN', '-550.00 MXN', '-700.00 MXN'], running(last_response.body)
  end

  # Page 2 holds the 50 oldest, so its top row is the 50th compra.
  def test_balance_column_carries_over_from_the_pages_before
    amex_rows(250)
    get '/journal', account: 'Liabilities:AMEX', page: '2'

    assert_equal '-7,750.00 MXN', running(last_response.body).first
  end

  def test_balance_column_is_absent_off_the_balance_sheet_with_a_search_or_with_an_amount_sort
    [{}, { account: 'Expenses' }, { account: 'Liabilities:AMEX', q: 'amazon' },
     { account: 'Liabilities:AMEX', sort: 'amount-desc' }].each do |query|
      get '/journal', query

      refute_includes last_response.body, 'running"', query
    end
    refute_includes @reports.calls.map(&:first), :opening
  end

  def test_balance_column_and_balance_line_share_one_opening_query
    get '/journal', account: 'Liabilities:AMEX', chart: 'balance'

    assert_includes last_response.body, 'class="running"'
    assert_equal(1, @reports.calls.count { |call| call.first == :opening })
  end

  def test_transaction_and_balance_rows_in_error_are_marked_with_the_message
    @reports.check_errors = [
      { code: 'E1001', message: 'Cuenta sin abrir', file: 'accounts/AMEX/AMEX 2607.beancount', line: 10, end_line: 15 },
      { code: 'E2001', message: 'Balance failed for Liabilities:AMEX: expected -150.00 MXN, got -425.50 MXN',
        file: 'accounts/AMEX/AMEX 2607.beancount', line: 1, end_line: 2 }
    ]
    with_amex_balance
    get '/journal', account: 'Liabilities:AMEX'
    body = last_response.body

    assert_includes body, '<li class="txn err">'
    assert_includes body, '<span class="status failed">E1001 Cuenta sin abrir</span>'
    assert_includes body, '<li class="balance err">'
    assert_includes body, '<span class="status failed">Saldo</span>'
    assert_includes body, '<p class="why">No cuadra: el ledger suma -425.50 MXN, ' \
                          '275.50 menos que el saldo de -150.00.</p>'
  end

  # Three Expenses rows: compra (2026-07-05, 150), Nómina (07-20, 5000) and a
  # third one whose date and amount order differently, chicle (07-25, 10).
  def journal_rows_with_chicle
    rows = @reports.journal('Expenses', nil, nil)
    rows << rows.first.merge(date: Date.new(2026, 7, 25), narration: 'chicle',
                             postings: [{ account: 'Expenses:Compras', amount: { 'MXN' => BigDecimal('10') },
                                          matched: true }])
    @reports.rows = rows
  end

  def order_of(body) = %w[compra Nómina chicle segunda].sort_by { |word| body.index(word) || body.size }

  # Newest first is date-asc reversed, within a day too, so a running balance reads the same either way.
  def test_journal_lists_the_newest_first_and_reverses_the_ledger_order_within_a_day
    rows = @reports.journal('', nil, nil)
    rows << rows.first.merge(narration: 'segunda')
    @reports.rows = rows
    get '/journal'

    assert_equal %w[Nómina segunda compra chicle], order_of(last_response.body)
  end

  def test_journal_sort_date_asc_lists_the_oldest_first
    get '/journal', sort: 'date-asc'

    assert_equal %w[compra Nómina chicle segunda], order_of(last_response.body)
  end

  # A spend is negative, so the largest spend is the lowest amount.
  def test_journal_sorts_by_the_headline_sum_of_an_account
    journal_rows_with_chicle
    get '/journal', account: 'Expenses', sort: 'amount-desc'
    assert_equal %w[chicle compra Nómina segunda], order_of(last_response.body)

    get '/journal', account: 'Expenses', sort: 'amount-asc'
    assert_equal %w[Nómina compra chicle segunda], order_of(last_response.body)
  end

  def test_journal_unknown_sort_and_amount_sort_without_an_account_fall_back_to_newest_first
    journal_rows_with_chicle
    get '/journal', account: 'Expenses', sort: 'payee'
    assert_equal %w[chicle Nómina compra segunda], order_of(last_response.body)

    get '/journal', sort: 'amount-desc'
    assert_equal %w[chicle Nómina compra segunda], order_of(last_response.body)
  end

  def test_journal_order_links_flip_the_current_key_and_mark_it
    get '/journal', account: 'Expenses', period: '2026'
    body = last_response.body
    assert_match(%r{<p class="order">.*?</p>\s*<ol class="ledger">}m, body)
    assert_includes body, '<a href="/journal?period=2026&amp;account=Expenses&amp;sort=date-asc" ' \
                          'aria-current="true">Fecha ▾</a>'
    assert_includes body, '<a href="/journal?period=2026&amp;account=Expenses&amp;sort=amount-desc">Monto</a>'

    get '/journal', account: 'Expenses', period: '2026', sort: 'amount-asc'
    body = last_response.body
    assert_includes body, '<a href="/journal?period=2026&amp;account=Expenses">Fecha</a>'
    assert_includes body, '<a href="/journal?period=2026&amp;account=Expenses&amp;sort=amount-desc" ' \
                          'aria-current="true">Monto ▴</a>'
  end

  def test_journal_order_line_has_no_monto_without_an_account_and_is_absent_without_rows
    get '/journal', period: '2026', sort: 'date-asc'
    body = last_response.body
    assert_includes body, '<a href="/journal?period=2026" aria-current="true">Fecha ▴</a>'
    refute_includes body, 'Monto'

    @reports.rows = []
    get '/journal', account: 'Expenses'
    refute_includes last_response.body, 'class="order"'
  end

  def test_journal_sort_rides_the_toolbar_links_and_the_forms_but_not_the_links_to_the_reports
    get '/journal', account: 'Expenses', q: 'uber', period: '2026-07', sort: 'date-asc'
    body = last_response.body

    filter = 'account=Expenses&amp;q=uber&amp;sort=date-asc'
    assert_includes body, %(<a href="/journal?period=2026&amp;#{filter}">Año</a>)
    assert_includes body, %(<a href="/journal?period=2026-07&amp;mxn=0&amp;#{filter}">Por moneda</a>)
    assert_includes body, %(<a href="/journal?period=2026-06&amp;#{filter}" aria-label="Anterior">)
    assert_includes body, '<a href="/reports/income?period=2026-07">Estado de resultados</a>'
    hidden = '<input type="hidden" name="sort" value="date-asc">'
    assert_match(%r{<form method="get" action="/journal" class="period">.*#{hidden}.*</form>}m, body)
    assert_match(%r{<form method="get" action="/journal" role="search">.*#{hidden}.*</form>}m, body)
  end

  def test_journal_toolbar_links_carry_the_account_and_the_search_text
    get '/journal', account: 'Expenses:Compras', q: 'uber', period: '2026-07'
    body = last_response.body

    assert_includes body, '<a href="/journal?period=2026&amp;account=Expenses%3ACompras&amp;q=uber">Año</a>'
    assert_includes body,
                    '<a href="/journal?period=2026-06&amp;account=Expenses%3ACompras&amp;q=uber" aria-label="Anterior">'
  end

  def test_journal_date_is_the_edit_button_and_carries_the_statement_only_for_a_statement_file
    get '/journal'
    body = last_response.body

    assert_includes body, '<time datetime="2026-07-05"><button type="button" class="edit" ' \
                          'data-file="accounts/AMEX/AMEX 2607.beancount" data-line="12" ' \
                          'data-statement="/accounts/AMEX/2607">2026-07-05</button></time>'
    assert_includes body, '<time datetime="2026-07-20"><button type="button" class="edit" ' \
                          'data-file="transactions.beancount" data-line="3">2026-07-20</button></time>'
    refute_includes body, '<li class="tools">'
  end

  def test_journal_edit_dialog_has_a_statement_link_in_its_meta_line
    get '/journal'

    body = last_response.body
    assert_includes body, '<script src="/editor.js" defer></script>'
    dialog = ['<dialog id="edit">', '<button type="button" data-tab="fields" aria-pressed="true">Campos</button>',
              '<button type="button" data-tab="code" aria-pressed="false">Beancount</button>',
              '<p class="meta"><a class="statement"></a></p>',
              '<form class="fields" method="post" action="/edit">',
              '<input id="edit-payee" name="payee" list="edit-payees"', '<datalist id="edit-payees">',
              '<input id="edit-narration" name="narration"', '<div class="postings" role="group"',
              '<form class="code" method="post" action="/edit">', '<input type="hidden" name="line">',
              '<textarea name="content" hidden'].map { |s| Regexp.escape(s) }.join('.*')
    assert_match(/#{dialog}/m, body)
  end

  def test_chart_menu_sits_in_the_search_form_of_an_account
    get '/journal', account: 'Expenses', period: '2026'
    menu = '<select name="chart" aria-label="Gráficas"><option value="">Gráficas…</option>' \
           '<option value="history">Histograma</option><option value="balance" disabled>Saldo</option>' \
           '<option value="accounts">Subcuentas</option><option value="payees">Contrapartes</option></select>'
    assert_match(%r{<form method="get" action="/journal" role="search">.*#{Regexp.escape(menu)}.*<input type="search"}m,
                 last_response.body)

    get '/journal', period: '2026'
    refute_includes last_response.body, 'Gráficas'

    get '/reports/income', account: 'Expenses', period: '2026'
    refute_includes last_response.body, 'Gráficas'
  end

  # A balance-sheet account gets the balance line instead of the histogram.
  def test_chart_menu_swaps_the_histogram_for_the_balance_on_a_balance_sheet_account
    get '/journal', account: 'Liabilities:AMEX', period: '2026', chart: 'history'
    body = last_response.body

    assert_includes body, '<option value="history" disabled>Histograma</option><option value="balance">Saldo</option>'
    refute_includes body, 'chart-data'
  end

  # The other charts keep the report sign, so a spend draws upward while its row reads negative.
  def test_histogram_keeps_the_report_sign
    get '/journal', account: 'Expenses:Compras', period: '2026-07', chart: 'history'

    assert_includes last_response.body, '"currency":"MXN","amount":150.0,"account":"Expenses:Compras"'
    assert_includes last_response.body, '<data class="debit" value="-150.0">-150.00 MXN</data>'
  end

  # The balance line is the Saldo column drawn: the same sign, so a debt runs under zero.
  def test_chart_embeds_the_opening_balance_in_the_sign_of_the_rows_for_the_balance_line
    get '/journal', account: 'Liabilities:AMEX', period: '2026-07', chart: 'balance'
    body = last_response.body

    assert_includes body, '<option value="balance" selected>Saldo</option>'
    assert_includes body, '"chart":"balance","period":{"from":"2026-07-01","to":"2026-07-31","resolution":"month"},' \
                          '"postings":[{"date":"2026-07-05","currency":"MXN","amount":-150.0,' \
                          '"account":"Liabilities:AMEX","payee":"AMAZON"}],"opening":{"MXN":-250.0}}</script>'
    assert_includes @reports.calls, [:opening, 'Liabilities:AMEX', Date.new(2026, 7, 1), Date.new(2026, 7, 31), true]

    get '/journal', account: 'Liabilities:AMEX', period: '2026-07', chart: 'balance', mxn: '0'
    assert_includes @reports.calls, [:opening, 'Liabilities:AMEX', Date.new(2026, 7, 1), Date.new(2026, 7, 31), false]
  end

  def test_chart_menu_disables_the_balance_line_with_a_search_text
    get '/journal', account: 'Liabilities:AMEX', period: '2026', q: 'amazon', chart: 'balance'
    body = last_response.body

    assert_includes body, '<option value="balance" disabled>Saldo</option>'
    refute_includes body, 'chart-data'
    refute_includes @reports.calls.map(&:first), :opening
  end

  def test_chart_without_an_opening_balance_shows_the_error_and_no_chart
    @reports.opening_error = 'rledger: boom'
    get '/journal', account: 'Liabilities:AMEX', period: '2026', chart: 'balance'

    assert_equal 502, last_response.status
    assert_includes last_response.body, 'rledger: boom'
    refute_includes last_response.body, 'chart-data'
  end

  def test_chart_menu_disables_a_treemap_with_one_group_and_ignores_a_request_for_it
    get '/journal', account: 'Income:Salary', period: '2026', chart: 'accounts'
    body = last_response.body

    assert_includes body, '<option value="history">Histograma</option><option value="balance" disabled>Saldo</option>' \
                          '<option value="accounts" disabled>Subcuentas</option>' \
                          '<option value="payees" disabled>Contrapartes</option>'
    refute_includes body, 'selected>Subcuentas'
    refute_includes body, 'd3.min.js'
    refute_includes body, 'chart-data'
  end

  def test_chart_block_follows_the_journal_head_and_needs_rows
    get '/journal', account: 'Income:Salary', period: '2026', chart: 'history'
    assert_match(%r{</header>\s*<section class="chart" aria-label="Gráfica">}, last_response.body)

    @reports.error = 'rledger: boom'
    get '/journal', account: 'Income:Salary', period: '2026', chart: 'history'
    refute_includes last_response.body, 'chart-data'
    refute_includes last_response.body, 'Gráficas'
  end

  def test_chart_embeds_the_matched_postings_in_the_report_sign_and_the_period_cut_at_today
    get '/journal', account: 'Income:Salary', period: '2026', chart: 'history'
    body = last_response.body

    assert_includes body, '<script src="/d3.min.js" defer></script><script src="/charts.js" defer></script>'
    assert_includes body, '<option value="history" selected>Histograma</option>'
    period = %({"from":"2026-01-01","to":"#{Date.today.iso8601}","resolution":"year"})
    assert_includes body, '<script type="application/json" id="chart-data">' \
                          "{\"chart\":\"history\",\"period\":#{period}," \
                          '"postings":[{"date":"2026-07-20","currency":"MXN","amount":30000.0,' \
                          '"account":"Income:Salary","payee":null}]}</script>'
  end

  def test_chart_period_ends_at_the_last_day_of_a_closed_period
    get '/journal', account: 'Expenses', period: '2026-07', chart: 'history'

    assert_includes last_response.body, '"period":{"from":"2026-07-01","to":"2026-07-31","resolution":"month"}'
  end

  def test_journal_without_the_chart_loads_no_script_and_no_data
    get '/journal', account: 'Expenses', period: '2026'
    body = last_response.body

    refute_includes body, 'd3.min.js'
    refute_includes body, 'charts.js'
    refute_includes body, 'chart-data'
  end

  def test_chart_rides_the_toolbar_links_and_the_forms_but_not_the_links_to_the_reports
    get '/journal', account: 'Expenses', q: 'uber', period: '2026-07', chart: 'history'
    body = last_response.body

    filter = 'account=Expenses&amp;q=uber&amp;chart=history'
    assert_includes body, %(<a href="/journal?period=2026&amp;#{filter}">Año</a>)
    assert_includes body, %(<a href="/journal?period=2026-07&amp;mxn=0&amp;#{filter}">Por moneda</a>)
    assert_includes body, '<a href="/reports/income?period=2026-07">Estado de resultados</a>'
    hidden = '<input type="hidden" name="chart" value="history">'
    assert_match(%r{<form method="get" action="/journal" class="period">.*#{hidden}.*</form>}m, body)
    assert_match(%r{<form method="get" action="/journal" role="search">.*<select name="chart".*</form>}m, body)
  end

  def test_each_report_offers_its_own_diagram_as_a_third_view_and_the_journal_does_not
    get '/reports/income', period: '2025-05'
    body = last_response.body

    assert_includes body, '<nav class="tabs currency" aria-label="Moneda">'
    assert_includes body, '<a href="/reports/income?period=2025-05" aria-current="true">Tabla</a>'
    assert_includes body, '<a href="/reports/income?period=2025-05&amp;chart=sankey">Diagrama</a>'

    get '/reports/balance', period: '2025-05'
    assert_includes last_response.body, '<a href="/reports/balance?period=2025-05&amp;chart=icicle">Diagrama</a>'
    get '/journal', period: '2025-05'
    refute_includes last_response.body, 'Diagrama'
  end

  def test_a_report_ignores_the_diagram_of_the_other
    get '/reports/balance', period: '2026', chart: 'sankey'
    refute_includes last_response.body, 'chart-data'
    assert_includes last_response.body, '<a href="/reports/balance?period=2026" aria-current="true">MXN</a>'
  end

  # Market value in MXN, as on the sheet. A negative or unpriced asset has no area, and the
  # other sections are not assets.
  def test_icicle_replaces_the_tables_with_the_positive_mxn_assets
    @reports.define_singleton_method(:balance) do |*|
      { 'Assets:Bank' => { 'MXN' => BigDecimal('1100') }, 'Assets:Broker:AAPL' => { 'MXN' => BigDecimal('2500.5') },
        'Assets:Overdrawn' => { 'MXN' => BigDecimal('-30') }, 'Assets:Unpriced' => { 'XYZ' => BigDecimal('4') },
        'Liabilities:Card' => { 'MXN' => BigDecimal('-250') } }
    end
    get '/reports/balance', period: '2026', chart: 'icicle'
    body = last_response.body

    assert_includes body, '<script src="/d3.min.js" defer></script><script src="/charts.js" defer></script>'
    assert_includes body, '<a href="/reports/balance?period=2026&amp;chart=icicle" aria-current="true">Diagrama</a>'
    assert_includes body, '<a href="/reports/balance?period=2026">Tabla</a>'
    assert_includes body, '<script type="application/json" id="chart-data">{"chart":"icicle","period":"2026",' \
                          '"rows":[{"account":"Assets:Bank","amount":1100.0},' \
                          '{"account":"Assets:Broker:AAPL","amount":2500.5}]}</script>'
    assert_match(%r{</div>\s*<section class="chart icicle" aria-label="Gráfica">}, body)
    assert_includes body, '<div class="tables behind">'
  end

  def test_icicle_needs_mxn_and_assets
    get '/reports/balance', period: '2026', chart: 'icicle', mxn: '0'
    refute_includes last_response.body, 'chart-data'
    refute_includes last_response.body, 'd3.min.js'
    assert_includes last_response.body, '<div class="tables">'

    @reports.define_singleton_method(:balance) { |*| { 'Liabilities:Card' => { 'MXN' => BigDecimal('-250') } } }
    get '/reports/balance', period: '2026', chart: 'icicle'
    refute_includes last_response.body, 'chart-data'
    assert_includes last_response.body, '<div class="tables">'

    @reports.error = 'rledger: boom'
    get '/reports/balance', period: '2026', chart: 'icicle'
    refute_includes last_response.body, 'chart-data'
  end

  def test_sankey_replaces_the_tables_with_the_mxn_flows_of_the_leaves
    get '/reports/income', period: '2026', chart: 'sankey'
    body = last_response.body

    assert_includes body, '<script src="/d3.min.js" defer></script><script src="/d3-sankey.min.js" defer></script>' \
                          '<script src="/charts.js" defer></script>'
    assert_includes body, '<a href="/reports/income?period=2026&amp;chart=sankey" aria-current="true">Diagrama</a>'
    assert_includes body, '<a href="/reports/income?period=2026">Tabla</a>'
    assert_includes body, '<script type="application/json" id="chart-data">{"chart":"sankey","period":"2026",' \
                          '"rows":[{"account":"Expenses:Food:Tacos","amount":100.5},' \
                          '{"account":"Income:Salary","amount":1500.0}]}</script>'
    assert_match(%r{</div>\s*<section class="chart sankey" aria-label="Gráfica">}, body)
    assert_includes body, '<div class="tables behind">'
  end

  def test_sankey_needs_mxn_and_rows
    get '/reports/income', period: '2026', chart: 'sankey', mxn: '0'
    body = last_response.body

    refute_includes body, 'chart-data'
    refute_includes body, 'd3.min.js'
    assert_includes body, '<div class="tables">'

    @reports.define_singleton_method(:income) { |*| {} }
    get '/reports/income', period: '2026', chart: 'sankey'
    refute_includes last_response.body, 'chart-data'
    assert_includes last_response.body, '<div class="tables">'

    @reports.error = 'rledger: boom'
    get '/reports/income', period: '2026', chart: 'sankey'
    refute_includes last_response.body, 'chart-data'
  end

  def test_sankey_rides_the_period_links_but_not_the_links_to_the_other_pages
    get '/reports/income', period: '2026-07', chart: 'sankey'
    body = last_response.body

    assert_includes body, '<a href="/reports/income?period=2026&amp;chart=sankey">Año</a>'
    assert_includes body, '<a href="/reports/income?period=2026-06&amp;chart=sankey" aria-label="Anterior">'
    hidden = '<input type="hidden" name="chart" value="sankey">'
    assert_match(%r{<form method="get" action="/reports/income" class="period">.*#{hidden}.*</form>}m, body)
    assert_includes body, '<a href="/reports/income?period=2026-07">Tabla</a>'
    refute_includes body, 'Por moneda', 'the diagram is always in MXN'
    assert_includes body, '<a href="/reports/balance?period=2026-07">Balance general</a>'
    assert_includes body, '<a href="/journal?period=2026-07">Diario</a>'
  end

  def test_journal_period_menu_keeps_the_account_and_the_search_text
    get '/journal', account: 'Expenses', q: 'uber', period: '2026-07'

    hidden = '<input type="hidden" name="account" value="Expenses">.*<input type="hidden" name="q" value="uber">'
    assert_match(%r{<form method="get" action="/journal" class="period">.*#{hidden}.*<select name="period"}m,
                 last_response.body)
  end

  STATEMENT = "2026-07-05 * \"AMAZON\" \"compra\"\n  Liabilities:AMEX  -150.00 MXN\n  Expenses:Compras\n\n" \
              "2026-07-06 * \"Uber\"\n  Liabilities:AMEX  -50.00 MXN\n  Expenses:Transporte\n"

  # The edit routes read and write a real file, so they get a ledger on disk.
  def with_statement
    with_ledger_dir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'accounts', 'AMEX'))
      path = File.join(dir, 'accounts', 'AMEX', 'AMEX 2607.beancount')
      File.write(path, STATEMENT)
      yield path
    end
  end

  def test_edit_answers_with_the_block_of_the_transaction_as_json
    with_statement do
      get '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2

      assert_equal 200, last_response.status
      assert_includes last_response.content_type, 'application/json'
      fields = { 'flag' => '*', 'payee' => 'AMAZON', 'narration' => 'compra', 'description' => ['compra'],
                 'source_desc' => false,
                 'postings' => [{ 'index' => 1, 'account' => 'Liabilities:AMEX', 'rest' => '-150.00 MXN',
                                  'amount' => '-150.0', 'currency' => 'MXN' },
                                { 'index' => 2, 'account' => 'Expenses:Compras', 'rest' => '',
                                  'amount' => '150.0', 'currency' => 'MXN' }] }
      assert_equal({ 'first' => 1, 'last' => 3, 'text' => STATEMENT.lines[0..2].join, 'errors' => [],
                     'fields' => fields }, JSON.parse(last_response.body))
    end
  end

  def test_edit_gives_the_description_split_at_the_rfc_and_no_fields_off_a_transaction
    with_statement do |path|
      File.write(path, "2026-07-05 * \"OXXO CUERNAVACA RFCCCO8605231N4\"\n  Liabilities:AMEX  -9 MXN\n  Expenses:X\n" \
                       "2026-07-31 balance Liabilities:AMEX  -9 MXN\n")
      get '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 1

      assert_equal ['OXXO CUERNAVACA', 'RFCCCO8605231N4'], JSON.parse(last_response.body).dig('fields', 'description')

      get '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 4

      refute JSON.parse(last_response.body).key?('fields')
    end
  end

  def test_saving_the_fields_writes_them_into_the_transaction_and_commits_it
    with_statement do |path|
      original = STATEMENT.lines[0..2].join
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: original,
                    payee: 'Amazon', narration: 'Cables', account: { '2' => 'Expenses:Casa' }

      assert_equal 204, last_response.status
      assert_equal ["2026-07-05 * \"Amazon\" \"Cables\"\n", "  source_desc: \"compra\"\n",
                    "  Liabilities:AMEX  -150.00 MXN\n", "  Expenses:Casa\n"], File.read(path).lines[0..3]
      assert_equal 'Edición AMEX 2607: 2026-07-05 AMAZON', @repo.messages.first.lines.first.chomp
    end
  end

  # Campos's "Dividir": `split` has the parts of each posting, by its line.
  def test_the_fields_can_divide_a_posting
    with_statement do |path|
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: STATEMENT.lines[0..2].join,
                    payee: 'AMAZON', narration: 'compra', account: { '2' => 'Expenses:Casa' },
                    split: { '2' => [{ account: 'Assets:Por-cobrar:Ana', amount: '50' }] }

      assert_equal 204, last_response.status
      assert_equal ["  Liabilities:AMEX  -150.00 MXN\n", "  Expenses:Casa  100.00 MXN\n",
                    "  Assets:Por-cobrar:Ana  50.00 MXN\n"], File.read(path).lines[1..3]
      assert_equal 1, @repo.messages.size
    end
  end

  def test_a_part_that_cannot_be_written_is_422_with_its_message_and_leaves_the_file
    with_statement do |path|
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: STATEMENT.lines[0..2].join,
                    payee: 'AMAZON', narration: 'compra',
                    split: { '2' => [{ account: 'Expenses:Casa', amount: '150' }] }

      assert_equal 422, last_response.status
      assert_equal({ 'errors' => ['El monto de la parte debe ser mayor que cero y menor que 150.00 MXN'] },
                   JSON.parse(last_response.body))
      assert_equal STATEMENT, File.read(path)
      assert_empty @repo.messages
    end
  end

  def test_the_fields_can_put_a_posting_on_an_account_in_another_currency
    with_statement do |path|
      File.write(File.join(File.dirname(path, 3), 'main.beancount'), "2020-01-01 open Assets:Meta USD\n", mode: 'a')
      fields = { file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: STATEMENT.lines[0..2].join,
                 payee: 'AMAZON', narration: 'Ahorro', account: { '2' => 'Assets:Meta' } }
      post '/edit', **fields, foreign: { '2' => '' }

      assert_equal 422, last_response.status
      assert_equal ['La cuenta Assets:Meta solo acepta USD: falta el monto en USD'],
                   JSON.parse(last_response.body)['errors']
      assert_equal STATEMENT, File.read(path)

      post '/edit', **fields, foreign: { '2' => '5' }, split: { '2' => [{ account: 'Expenses:Casa', amount: '50' }] }

      assert_equal 204, last_response.status
      assert_equal ["  Liabilities:AMEX  -150.00 MXN\n", "  Assets:Meta  5.00 USD @@ 100.00 MXN\n",
                    "  Expenses:Casa  50.00 MXN\n"], File.read(path).lines[2..4]
    end
  end

  # The amount of a statement row is its posting on the statement's account, as the PDF has it.
  def test_the_posting_of_the_statements_own_account_cannot_be_divided
    with_statement do |path|
      File.write(File.join(File.dirname(path, 3), 'config', 'accounts.yaml'),
                 "AMEX:\n  beancount_account: Liabilities:AMEX\n")
      get '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2

      assert_equal [{ 'index' => 1, 'account' => 'Liabilities:AMEX', 'rest' => '-150.00 MXN' },
                    { 'index' => 2, 'account' => 'Expenses:Compras', 'rest' => '', 'amount' => '150.0',
                      'currency' => 'MXN' }], JSON.parse(last_response.body).dig('fields', 'postings')
    end
  end

  # Campos's "Abrir la cuenta y guardar": the save again with `open`, which the ledger then opens
  # on the first day of the month of the transaction, in the same commit.
  def post_fields_opening(account, fields = { '2' => account })
    post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: STATEMENT.lines[0..2].join,
                  payee: 'AMAZON', narration: 'compra', account: fields, open: account
  end

  def test_the_fields_can_open_the_account_that_they_name
    with_statement do |path|
      main = File.join(File.dirname(path, 3), 'main.beancount')
      File.write(main, "2026-01-01 open Liabilities:AMEX\n")
      post_fields_opening('Assets:Por-cobrar:Amex')

      assert_equal 204, last_response.status
      assert_equal "2026-01-01 open Liabilities:AMEX\n2026-07-01 open Assets:Por-cobrar:Amex\n", File.read(main)
      assert_includes File.read(path), "  Assets:Por-cobrar:Amex\n"
      assert_equal 1, @repo.messages.size
    end
  end

  # Two new accounts in one transaction: the dialog sends each one that the person approved.
  def test_the_fields_can_open_two_accounts_in_one_save
    with_statement do |path|
      main = File.join(File.dirname(path, 3), 'main.beancount')
      File.write(main, "2026-01-01 open Liabilities:AMEX\n")
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: STATEMENT.lines[0..2].join,
                    payee: 'AMAZON', narration: 'compra', account: { '2' => 'Expenses:Nueva' },
                    split: { '2' => [{ account: 'Assets:Por-cobrar:Ana', amount: '50' }] },
                    open: ['Expenses:Nueva', 'Assets:Por-cobrar:Ana']

      assert_equal 204, last_response.status
      assert_equal "2026-01-01 open Liabilities:AMEX\n2026-07-01 open Expenses:Nueva\n" \
                   "2026-07-01 open Assets:Por-cobrar:Ana\n", File.read(main)
    end
  end

  def test_an_open_that_fails_the_check_leaves_both_files
    with_statement do |path|
      main = File.join(File.dirname(path, 3), 'main.beancount')
      File.write(main, "2026-01-01 open Liabilities:AMEX\n")
      @reports.check_errors = -> { File.read(path).include?('Por-cobrar') ? [{ code: 'E9', file: 'x', line: 1 }] : [] }
      post_fields_opening('Assets:Por-cobrar:Amex')

      assert_equal 422, last_response.status
      assert_equal "2026-01-01 open Liabilities:AMEX\n", File.read(main)
      assert_equal STATEMENT, File.read(path)
    end
  end

  # No `open` line for an account that the transaction does not post to, that is open or closed
  # already, that Beancount refuses, or for a whole file, which has no one date.
  def test_an_open_that_the_edit_does_not_need_writes_no_line
    with_statement do |path|
      main = File.join(File.dirname(path, 3), 'main.beancount')
      opens = "2026-01-01 open Liabilities:AMEX\n2026-01-01 open Expenses:Vieja\n2026-02-01 close Expenses:Vieja\n"
      File.write(main, opens)
      post_fields_opening('Assets:Otra', { '2' => 'Expenses:Compras' })
      post_fields_opening('Liabilities:AMEX', {})
      post_fields_opening('Expenses:Vieja')
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', original: File.read(path),
                    content: File.read(path).sub('Vieja', 'Nueva'), open: 'Expenses:Nueva'

      assert_equal 204, last_response.status
      assert_equal opens, File.read(main)
    end
  end

  def test_edit_answers_with_the_errors_that_start_inside_the_block
    with_statement do
      inside = { code: 'E1001', message: 'Account Expenses:Compras was never opened',
                 file: 'accounts/AMEX/AMEX 2607.beancount', line: 1, end_line: 4 }
      later = inside.merge(line: 5, end_line: 8)
      @reports.check_errors = [inside, later, inside.merge(file: 'main.beancount')]
      get '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2

      assert_equal [inside.transform_keys(&:to_s)], JSON.parse(last_response.body)['errors']

      get '/edit', file: 'accounts/AMEX/AMEX 2607.beancount'

      assert_equal [inside, later].map { |e| e.transform_keys(&:to_s) }, JSON.parse(last_response.body)['errors']
    end
  end

  def test_edit_is_404_outside_the_ledger_or_off_a_transaction
    with_statement do
      get '/edit', file: '../etc/passwd.beancount', line: 1
      assert_equal 404, last_response.status

      get '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 99
      assert_equal 404, last_response.status
    end
  end

  def test_saving_an_edit_writes_the_file_and_commits_with_the_transaction_in_the_subject
    with_statement do |path|
      original = STATEMENT.lines[0..2].join
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: original,
                    content: original.sub('Compras', 'Casa')

      assert_equal 204, last_response.status
      assert_includes File.read(path), "  Expenses:Casa\n"
      assert_equal 2, @reports.checks
      assert_equal 'Edición AMEX 2607: 2026-07-05 AMAZON', @repo.messages.first.lines.first.chomp
    end
  end

  def test_an_edit_that_fails_the_check_is_422_with_the_errors_and_leaves_the_file
    with_statement do |path|
      casa = { code: 'E1001', message: 'Account Expenses:Casa was never opened',
               file: 'accounts/AMEX/AMEX 2607.beancount', line: 1 }
      @reports.check_errors = -> { File.read(path).include?('Casa') ? [casa] : [] }
      original = STATEMENT.lines[0..2].join
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: original,
                    content: original.sub('Compras', 'Casa')

      assert_equal 422, last_response.status
      assert_includes last_response.content_type, 'application/json'
      assert_equal({ 'errors' => [{ 'code' => 'E1001', 'message' => 'Account Expenses:Casa was never opened',
                                    'file' => 'accounts/AMEX/AMEX 2607.beancount', 'line' => 1 }] },
                   JSON.parse(last_response.body))
      assert_equal STATEMENT, File.read(path)
      assert_empty @repo.messages
    end
  end

  def test_edit_without_a_line_answers_with_the_whole_file
    with_statement do
      get '/edit', file: 'accounts/AMEX/AMEX 2607.beancount'

      assert_equal 200, last_response.status
      assert_equal({ 'first' => 1, 'last' => 7, 'text' => STATEMENT, 'errors' => [] }, JSON.parse(last_response.body))
    end
  end

  def test_saving_the_whole_file_commits_with_the_statement_as_the_subject
    with_statement do |path|
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', original: STATEMENT,
                    content: STATEMENT.sub('Uber', 'Didi')

      assert_equal 204, last_response.status
      assert_equal STATEMENT.sub('Uber', 'Didi'), File.read(path)
      assert_equal ['Edición AMEX 2607'], @repo.messages
    end
  end

  def test_files_page_shows_the_file_in_the_editor_with_its_statement_link
    with_statement do
      get '/files/accounts/AMEX/AMEX%202607.beancount'

      assert_equal 200, last_response.status
      body = last_response.body
      assert_includes body, '<h1 class="file">accounts/AMEX/AMEX 2607.beancount</h1>'
      assert_includes body, '<a href="/accounts/AMEX/2607">Ver estado de cuenta</a>'
      assert_includes body, '<button type="button" class="edit-file">Editar</button>'
      assert_includes body, '<input type="hidden" name="file" value="accounts/AMEX/AMEX 2607.beancount">'
      assert_includes body, '<span class="line" id="L5"><span class="bc-date">2026-07-06</span>'
      assert_includes body, '<script src="/editor.js" defer></script>'
    end
  end

  def test_files_page_of_a_plain_ledger_file_has_no_statement_link_and_says_guardado
    with_statement do
      File.write(File.join(Dineritos::Config.ledger_dir, 'balances.beancount'), "2026-07-31 balance Assets:X 1 MXN\n")
      get '/files/balances.beancount', saved: 1

      assert_equal 200, last_response.status
      refute_includes last_response.body, 'Ver estado de cuenta'
      assert_includes last_response.body, '<p class="notice">Guardado</p>'
    end
  end

  def test_files_page_is_404_outside_the_ledger_or_for_another_kind_of_file
    with_statement do
      get '/files/../outside.beancount'
      assert_equal 404, last_response.status

      get '/files/config/accounts.yaml'
      assert_equal 404, last_response.status

      get '/files/nope.beancount'
      assert_equal 404, last_response.status
    end
  end

  def test_a_stale_edit_is_409
    with_statement do
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: "2026-07-05 * \"other\"\n",
                    content: 'x'

      assert_equal 409, last_response.status
      assert_includes last_response.body, 'cambió'
    end
  end

  def test_a_failed_push_after_a_valid_edit_is_502_and_says_the_file_is_saved
    with_statement do |path|
      @repo.error = 'git push: rejected'
      original = STATEMENT.lines[0..2].join
      post '/edit', file: 'accounts/AMEX/AMEX 2607.beancount', line: 2, original: original,
                    content: original.sub('Compras', 'Casa')

      assert_equal 502, last_response.status
      assert_includes last_response.body, 'git push: rejected'
      assert_includes File.read(path), "  Expenses:Casa\n"
    end
  end

  def test_journal_calls_the_query_with_the_account
    from = Date.new(Date.today.year, 1, 1)
    to = Date.new(Date.today.year, 12, 31)
    get '/journal', account: 'Expenses:Food'

    assert_includes @reports.calls, [:journal_index, 'Expenses:Food', from, to, true, nil]
  end

  def test_journal_calls_the_query_with_the_search_text
    get '/journal', q: 'uber'

    assert_equal 'uber', @reports.calls.assoc(:journal_index)[5]
  end

  def test_journal_calls_the_query_with_the_currency_choice
    get '/journal', mxn: '0'

    queries = @reports.calls.select { |call| %i[journal_index journal].include?(call.first) }

    assert_equal([false, false], queries.map { |call| call[4] })
  end

  def test_an_account_with_a_quote_or_a_space_is_rejected_before_the_query_runs
    get '/journal', account: "It's"
    assert_equal 404, last_response.status

    get '/journal', account: 'Expenses Food'
    assert_equal 404, last_response.status

    assert_empty @reports.calls
  end

  def test_journal_error_renders_the_message_with_502
    @reports.error = 'error: rledger salió con 1'
    get '/journal'

    assert_equal 502, last_response.status
    assert_includes last_response.body, '<p class="error" role="alert">error: rledger salió con 1</p>'
  end

  def test_income_amount_cells_link_to_the_journal_and_leave_empty_cells_plain
    get '/reports/income', period: '2025-05'
    body = last_response.body

    assert_includes body, '<a href="/journal?account=Expenses%3AFood%3ATacos&amp;period=2025-05">100.50</a>'
    assert_match %r{Fees</th>\s*<td class="amount" data-label="MXN"></td>}, body
    assert_includes body, '<a href="/journal?account=Expenses%3AFees&amp;period=2025-05">3.00</a>'
  end

  def test_income_root_row_is_the_title_with_the_total_and_there_is_no_total_row
    get '/reports/income', period: '2025-05', mxn: '0'
    body = last_response.body

    assert_match(%r{<thead>\s*<tr class="root">\s*<th scope="row">Gastos</th>\s*<td class="amount"}, body)
    assert_includes body, '<a href="/journal?account=Expenses&amp;period=2025-05&amp;mxn=0">100.50</a>'
    assert_match(%r{<tr class="root">\s*<th scope="row">Ingresos</th>}, body)
    refute_includes body, '<tfoot>'
    refute_includes body, '<h2>Gastos</h2>'
    refute_includes body, '>Total<'
  end

  def test_balance_root_rows_are_the_titles
    get '/reports/balance'
    body = last_response.body

    %w[Activos Pasivos Capital].each { |title| assert_includes body, %(<th scope="row">#{title}</th>) }
    refute_includes body, '<tfoot>'
  end

  # The column headers are the sort links: Cuenta by name, each currency by its own column.
  # Fees has no MXN, so it sorts as zero: last under MXN-desc, first by name.
  def test_report_column_headers_sort_and_flip_the_current_key
    get '/reports/income', period: '2026'
    body = last_response.body
    assert_operator body.index('data-account="Expenses:Fees"'), :<, body.index('data-account="Expenses:Food"')
    assert_includes body,
                    '<th><a href="/reports/income?period=2026&amp;sort=name-desc" aria-current="true">Cuenta ▴</a></th>'
    assert_includes body, '<th class="amount"><a href="/reports/income?period=2026&amp;sort=MXN-desc">MXN</a></th>'
    assert_includes body, '<th class="amount"><a href="/reports/income?period=2026&amp;sort=USD-desc">USD</a></th>'

    get '/reports/income', period: '2026', sort: 'MXN-desc'
    body = last_response.body
    assert_operator body.index('data-account="Expenses:Food"'), :<, body.index('data-account="Expenses:Fees"')
    assert_includes body, '<th><a href="/reports/income?period=2026">Cuenta</a></th>'
    assert_includes body, '<a href="/reports/income?period=2026&amp;sort=MXN-asc" aria-current="true">MXN ▾</a>'

    get '/reports/income', period: '2026', mxn: '0', sort: 'USD-desc'
    body = last_response.body
    assert_operator body.index('data-account="Expenses:Fees"'), :<, body.index('data-account="Expenses:Food"')
    assert_includes body, 'href="/reports/income?period=2026&amp;mxn=0&amp;sort=USD-asc" aria-current="true">USD ▾</a>'

    get '/reports/income', period: '2026', sort: 'payee'
    assert_includes last_response.body, 'sort=name-desc" aria-current="true">Cuenta ▴</a>'
  end

  def test_report_sort_rides_between_the_reports_and_the_toolbar_but_not_into_the_journal
    get '/reports/income', period: '2026-07', sort: 'MXN-desc'
    body = last_response.body

    assert_includes body, '<a href="/reports/income?period=2026&amp;sort=MXN-desc">Año</a>'
    assert_includes body, '<a href="/reports/income?period=2026-07&amp;mxn=0&amp;sort=MXN-desc">Por moneda</a>'
    assert_includes body, '<a href="/reports/balance?period=2026-07&amp;sort=MXN-desc">Balance general</a>'
    assert_includes body, '<a href="/journal?period=2026-07">Diario</a>'
    assert_includes body, '<a href="/journal?account=Expenses%3AFood%3ATacos&amp;period=2026-07">100.50</a>'
    hidden = '<input type="hidden" name="sort" value="MXN-desc">'
    assert_match(%r{<form method="get" action="/reports/income" class="period">.*#{hidden}.*</form>}m, body)
  end

  # The three synthetic rows are not accounts, so they have no journal to link to.
  def test_balance_synthetic_rows_show_flipped_and_have_no_link
    get '/reports/balance'
    body = last_response.body

    assert_match %r{Utilidades-acumuladas</th>\s*<td class="amount" data-label="MXN">150\.00</td>}, body
    assert_match %r{Ganancias-no-realizadas</th>\s*<td class="amount" data-label="MXN">40\.00</td>}, body
    assert_match %r{Conversiones</th>\s*<td class="amount" data-label="MXN">10\.00</td>}, body
  end

  # Served under /l/<id>, as LedgerScope serves them, every link of a report stays in that ledger.
  def test_report_pages_and_their_diagrams_link_inside_the_ledger
    [['/reports/income', {}], ['/reports/balance', {}], ['/reports/income', { chart: 'sankey' }],
     ['/reports/balance', { chart: 'icicle', sort: 'MXN-desc' }]].each do |path, params|
      get path, params, 'SCRIPT_NAME' => LEDGER_ROOT

      assert_includes last_response.body, %(action="#{LEDGER_ROOT}/ledger/pull"), path
      assert_ledger_links last_response.body
    end
  end

  # Two pages of AMEX: account links, balance rows, the running balance, the Saldo chart,
  # the sort links and the pager, and the statement link that editor.js puts in the dialog.
  def test_journal_pages_link_inside_the_ledger
    amex_rows(250)
    with_amex_balance
    [{}, { account: 'Liabilities:AMEX', chart: 'balance' },
     { account: 'Liabilities:AMEX', sort: 'date-asc', page: '2' }].each do |params|
      get '/journal', params, 'SCRIPT_NAME' => LEDGER_ROOT

      assert_includes last_response.body, %(data-statement="#{LEDGER_ROOT}/accounts/AMEX/2607"), params
      assert_ledger_links last_response.body
    end
  end

  def test_an_empty_ledger_links_inside_the_ledger
    @reports.empty = true
    %w[/reports/income /reports/balance /journal].each do |path|
      get path, {}, 'SCRIPT_NAME' => LEDGER_ROOT

      assert_includes last_response.body, %(<a href="#{LEDGER_ROOT}/accounts/new">), path
      assert_ledger_links last_response.body
    end
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'config', 'accounts.yaml'), "AMEX:\n  beancount_account: Liabilities:AMEX\n")
      get '/reports/income', {}, 'SCRIPT_NAME' => LEDGER_ROOT

      assert_includes last_response.body, %(<a href="#{LEDGER_ROOT}/upload">)
    end
  end

  # The form posts inside the ledger with a plain `back`, and the answer returns inside it.
  def test_pull_form_round_trips_inside_the_ledger
    get '/reports/balance', {}, 'SCRIPT_NAME' => LEDGER_ROOT
    action, back = last_response.body.match(/action="(.*?)" class="ledger-head">\s*<input.*?value="(.*?)"/).captures
    assert_equal ["#{LEDGER_ROOT}/ledger/pull", '/reports/balance'], [action, back]

    post action.delete_prefix(LEDGER_ROOT), { back: back }, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_equal "#{LEDGER_ROOT}/reports/balance?pull=ok", URI(last_response.location).request_uri
  end
end
