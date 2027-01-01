# frozen_string_literal: true

require 'test_helper'
require 'date'

class ReportsTest < Minitest::Test
  include TestHelpers

  Reports = Dineritos::Reports

  def with_rledger(command, &)
    Dir.mktmpdir do |dir|
      script = File.join(dir, 'rledger')
      File.write(script, "#!/bin/sh\n#{command}\n")
      File.chmod(0o755, script)
      previous = ENV.fetch('RLEDGER', nil)
      ENV['RLEDGER'] = script
      with_ledger_dir(&)
    ensure
      previous ? ENV['RLEDGER'] = previous : ENV.delete('RLEDGER')
    end
  end

  # bin/dev reaches the ledger through tmp/dev/ledger, a symlink, and rledger
  # prints every file by its real path. Yields that real path.
  def with_symlinked_ledger_dir
    with_ledger_dir do |dir|
      Dir.mktmpdir do |links|
        link = File.join(links, 'ledger')
        File.symlink(dir, link)
        Dineritos::Ledger.current = Dineritos::Ledger.current.with(repo_dir: link)
        yield File.realpath(dir)
      end
    end
  end

  def test_query_parses_rows_into_amounts_by_currency
    rows = with_rledger("cat #{fixture_path('report/rows.json')}") { Reports.query('SELECT account') }

    assert_equal({ 'MXN' => BigDecimal('261992.28') }, rows['Assets:BBVA'])
    assert_equal BigDecimal('-74655.50'), rows['Equity:Opening-Balances']['USD']
  end

  def test_query_reads_the_row_objects_of_rledger_0_22
    json = { rows: [{ account: 'Assets:BBVA', total: { positions: [{ currency: 'MXN', number: '1.50' }] } }] }.to_json
    rows = with_rledger("echo '#{json}'") { Reports.query('SELECT account') }

    assert_equal({ 'Assets:BBVA' => { 'MXN' => BigDecimal('1.50') } }, rows)
  end

  def test_query_reads_the_inventories_of_rledger_0_25
    json = { rows: [['Assets:BBVA', { positions: [{ cost: nil, units: { currency: 'MXN', number: '1.50' } },
                                                  { cost: nil, units: { currency: 'USD', number: '2' } }] }]] }.to_json
    rows = with_rledger("echo '#{json}'") { Reports.query('SELECT account') }

    assert_equal({ 'Assets:BBVA' => { 'MXN' => BigDecimal('1.50'), 'USD' => BigDecimal('2') } }, rows)
  end

  # Without a conversion, rledger lists each lot of a commodity on its own.
  def test_query_adds_the_lots_of_one_commodity
    bare = %w[0 7 3].map { |number| { currency: 'ACME', number: number } }
    [bare, bare.map { |units| { cost: { currency: 'MXN', number: '20' }, units: units } }].each do |positions|
      json = { rows: [['Assets:Stock', { positions: positions }]] }.to_json
      rows = with_rledger("echo '#{json}'") { Reports.query('SELECT account') }

      assert_equal({ 'Assets:Stock' => { 'ACME' => BigDecimal('10') } }, rows)
    end
  end

  def test_a_missing_rledger_names_the_install_command
    with_env('RLEDGER' => '/nonexistent/rledger') do
      with_ledger_dir do
        error = assert_raises(Reports::Error) { Reports.first_date }
        assert_includes error.message, 'brew install rustledger'
        assert_includes error.message, 'RLEDGER'
      end
    end
  end

  def test_first_date_reads_the_scalar_row_in_either_shape
    with_rledger(%(echo '{"rows": [{"first": "2024-12-01"}]}')) do
      assert_equal Date.new(2024, 12, 1), Reports.first_date
    end
    with_rledger(%(echo '{"rows": [["2024-12-01"]]}')) { assert_equal Date.new(2024, 12, 1), Reports.first_date }
  end

  def test_first_date_is_nil_on_a_ledger_with_no_transactions
    with_rledger(%(echo '{"rows": [[""]]}')) { assert_nil Reports.first_date }
    with_rledger(%(echo '{"rows": []}')) { assert_nil Reports.first_date }
  end

  # A query that starts with `-` must not be an option of rledger: -o<path> would write a file.
  def test_run_ends_the_options_before_the_file_and_the_query
    seen = nil
    with_ledger_dir do |dir|
      Reports.stub(:capture, ->(*args) { seen = args and ['', '', 0] }) { Reports.run('-o/tmp/x', format: 'csv') }

      assert_equal ['-f', 'csv', '--', File.join(dir, 'main.beancount'), '-o/tmp/x'], seen.last(5)
    end
  end

  def test_query_raises_with_stderr_when_rledger_fails
    error = assert_raises(Reports::Error) do
      with_rledger('echo "error: file not found" >&2; exit 1') { Reports.query('SELECT account') }
    end

    assert_equal 'error: file not found', error.message
  end

  def test_query_raises_when_rledger_is_missing
    previous = ENV.fetch('RLEDGER', nil)
    ENV['RLEDGER'] = '/nonexistent/rledger'
    with_ledger_dir { assert_raises(Reports::Error) { Reports.query('SELECT account') } }
  ensure
    previous ? ENV['RLEDGER'] = previous : ENV.delete('RLEDGER')
  end

  def test_income_queries_the_interval_and_only_income_and_expenses
    seen = nil
    Reports.stub(:query, lambda { |bql|
      seen = bql
      {}
    }) { Reports.income(Date.new(2026, 1, 1), Date.new(2026, 9, 9)) }

    assert_includes seen, "SUM(CONVERT(position, 'MXN', 2026-09-09)) AS total"
    assert_includes seen, 'date >= 2026-01-01 AND date <= 2026-09-09'
    assert_includes seen, "account ~ '^(Income|Expenses)'"
  end

  def test_income_keeps_the_original_currencies_when_asked
    seen = nil
    Reports.stub(:query, lambda { |bql|
      seen = bql
      {}
    }) { Reports.income(Date.new(2026, 1, 1), Date.new(2026, 9, 9), mxn: false) }

    assert_includes seen, 'SUM(position) AS total'
    refute_includes seen, 'CONVERT'
  end

  # Every row keeps the ledger's sign (a credit is negative; the view flips Equity).
  # Cost over market is the unrealized row, and whatever is left closes the sheet.
  def test_balance_values_on_the_date_and_adds_the_synthetic_equity_rows
    market = {
      'Assets:Bank' => { 'MXN' => BigDecimal('1100') },
      'Assets:Stock' => { 'MXN' => BigDecimal('750') },
      'Income:Salary' => { 'MXN' => BigDecimal('-500') },
      'Expenses:Food' => { 'MXN' => BigDecimal('100'), 'USD' => BigDecimal('3') }
    }
    cost = { 'Assets:Bank' => { 'MXN' => BigDecimal('1100') }, 'Assets:Stock' => { 'MXN' => BigDecimal('400') } }
    seen = []
    sheet = Reports.stub(:query, lambda { |bql|
      seen << bql
      bql.include?('COST(') ? cost : market
    }) { Reports.balance(Date.new(2024, 4, 30), mxn: false) }

    assert_includes seen[0], 'VALUE(SUM(position), 2024-04-30) AS total WHERE date <= 2024-04-30'
    assert_includes seen[1], "SUM(COST(position)) AS total WHERE date <= 2024-04-30 AND account ~ '^Assets'"
    assert_equal({ 'MXN' => BigDecimal('1100') }, sheet['Assets:Bank'])
    assert_equal({ 'MXN' => BigDecimal('-400'), 'USD' => BigDecimal('3') }, sheet[Reports::EARNINGS])
    assert_equal({ 'MXN' => BigDecimal('-350') }, sheet[Reports::UNREALIZED])
    assert_equal({ 'MXN' => BigDecimal('-1100'), 'USD' => BigDecimal('-3') }, sheet[Reports::CONVERSIONS])
    refute sheet.key?('Income:Salary')
  end

  def test_balance_converts_market_and_cost_to_mxn_at_the_date
    seen = []
    Reports.stub(:query, lambda { |bql|
      seen << bql
      {}
    }) { Reports.balance(Date.new(2024, 4, 30)) }

    assert_includes seen[0], "SUM(CONVERT(position, 'MXN', 2024-04-30)) AS total"
    assert_includes seen[1], "SUM(CONVERT(COST(position), 'MXN', 2024-04-30)) AS total"
  end

  def test_opening_sums_the_subtree_before_the_period_at_the_closing_rate
    seen = nil
    opening = Reports.stub(:query, lambda { |bql|
      seen = bql
      { 'Assets:BBVA' => { 'MXN' => BigDecimal('100'), 'USD' => BigDecimal('5') },
        'Assets:BBVA:Ahorro' => { 'MXN' => BigDecimal('-100.5') } }
    }) { Reports.opening('Assets:BBVA', Date.new(2026, 1, 1), Date.new(2026, 9, 9)) }

    assert_includes seen, "SUM(CONVERT(position, 'MXN', 2026-09-09)) AS total WHERE date < 2026-01-01"
    assert_includes seen, "account ~ '^Assets:BBVA(:|$)' GROUP BY account"
    assert_equal({ 'MXN' => BigDecimal('-0.5'), 'USD' => BigDecimal('5') }, opening)
  end

  def test_opening_keeps_the_original_currencies_when_asked
    seen = nil
    Reports.stub(:query, lambda { |bql|
      seen = bql
      {}
    }) { Reports.opening('Liabilities', Date.new(2026, 7, 1), Date.new(2026, 7, 31), mxn: false) }

    assert_includes seen, 'SUM(position) AS total WHERE date < 2026-07-01'
    refute_includes seen, 'CONVERT'
  end

  # The BQL that `journal` would run, with the binary stubbed out.
  def journal_bql(*, **)
    seen = nil
    Reports.stub(:run, ->(bql) { seen = bql and '{"rows": []}' }) { Reports.journal(*, **) }
    seen
  end

  def test_journal_bql_has_no_account_clause
    # The prefix filter runs in Ruby: a transaction's other postings are needed too.
    seen = journal_bql('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 31))

    refute_includes seen, 'account ~'
  end

  def test_journal_bql_selects_id
    seen = journal_bql('', Date.new(2026, 8, 1), Date.new(2026, 8, 31))

    assert_includes seen, 'SELECT id, date, flag, payee, narration, filename, lineno, account,'
    assert_includes seen, "ENTRY_META('source_desc') AS original, ENTRY_META('cfdi') AS cfdi WHERE"
  end

  def test_journal_index_text_clause_is_escaped_when_given
    seen = index_bql('', Date.new(2026, 8, 1), Date.new(2026, 8, 31), text: "uber's")

    assert_includes seen, "AND (payee ~ 'uber.s' OR narration ~ 'uber.s')"
  end

  def test_journal_index_has_no_text_clause_when_blank
    seen = index_bql('Expenses', Date.new(2026, 8, 1), Date.new(2026, 8, 31), text: '   ')

    refute_includes seen, 'payee ~'
  end

  def test_journal_amount_expression_switches_with_mxn
    seen = journal_bql('', Date.new(2026, 8, 1), Date.new(2026, 8, 31))

    assert_includes seen, "CONVERT(position, 'MXN', 2026-08-31) AS amount"

    seen = journal_bql('', Date.new(2026, 8, 1), Date.new(2026, 8, 31), mxn: false)

    assert_includes seen, 'position AS amount'
    refute_includes seen, 'CONVERT'
  end

  def test_journal_bql_fetches_only_the_given_ids
    seen = journal_bql('', Date.new(2026, 8, 1), Date.new(2026, 8, 31), ids: [4, 7])

    assert_includes seen, 'AND id IN (4, 7)'
  end

  def test_journal_with_no_ids_runs_no_query
    rows = Reports.stub(:run, ->(_) { flunk 'ran a query' }) do
      Reports.journal('', Date.new(2026, 8, 1), Date.new(2026, 8, 31), ids: [])
    end

    assert_empty rows
  end

  def test_journal_entries_carry_their_id
    rows = with_rledger("cat #{fixture_path('report/journal.json')}") do
      Reports.journal('', Date.new(2026, 8, 1), Date.new(2026, 8, 1))
    end

    assert_equal([1, 2, 3], rows.map { |r| r[:id] })
  end

  def index_bql(*, **)
    seen = nil
    Reports.stub(:run, ->(bql) { seen = bql and '{"rows": []}' }) { Reports.journal_index(*, **) }
    seen
  end

  def test_journal_index_selects_only_the_matched_postings
    seen = index_bql('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 31), text: 'uber')

    assert_includes seen, "SELECT id, date, payee, account, CONVERT(position, 'MXN', 2026-08-31) AS amount"
    assert_includes seen, "AND account ~ '^Expenses:Food(:|$)'"
    assert_includes seen, "AND (payee ~ 'uber' OR narration ~ 'uber')"
  end

  def test_journal_index_without_an_account_is_one_row_per_transaction
    seen = index_bql('', Date.new(2026, 8, 1), Date.new(2026, 8, 31))

    assert_equal 'SELECT id, date WHERE date >= 2026-08-01 AND date <= 2026-08-31 GROUP BY id, date', seen
  end

  def test_journal_index_groups_matched_postings_by_transaction
    json = {
      columns: %w[id date payee account amount],
      rows: [[1, '2026-08-01', 'Uber', 'Expenses:Food:Delivery', { 'currency' => 'MXN', 'number' => '500.58' }],
             [1, '2026-08-01', 'Uber', 'Expenses:Food:Tips', { 'currency' => 'MXN', 'number' => '50' }],
             [2, '2026-08-02', nil, 'Expenses:Food', { 'currency' => 'MXN', 'number' => '20' }]]
    }.to_json

    index = with_rledger("echo '#{json}'") do
      Reports.journal_index('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 3))
    end

    assert_equal([1, 2], index.map { |e| e[:id] })
    assert_equal Date.new(2026, 8, 1), index.first[:date]
    assert_equal 'Uber', index.first[:payee]
    assert_equal [{ account: 'Expenses:Food:Delivery', amount: { 'MXN' => BigDecimal('500.58') }, matched: true },
                  { account: 'Expenses:Food:Tips', amount: { 'MXN' => BigDecimal('50') }, matched: true }],
                 index.first[:postings]
  end

  def test_journal_index_without_an_account_has_no_postings
    json = { columns: %w[id date], rows: [[1, '2026-08-01'], [2, '2026-08-02']] }.to_json

    index = with_rledger("echo '#{json}'") { Reports.journal_index('', Date.new(2026, 8, 1), Date.new(2026, 8, 3)) }

    assert_equal [{ id: 1, date: Date.new(2026, 8, 1), payee: nil, postings: [] },
                  { id: 2, date: Date.new(2026, 8, 2), payee: nil, postings: [] }], index
  end

  def test_journal_groups_rows_into_transactions_with_the_matched_postings_first
    rows = with_rledger("cat #{fixture_path('report/journal.json')}") do
      Reports.journal('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 1))
    end

    assert_equal 2, rows.length
    first, second = rows
    assert_equal Date.new(2026, 8, 1), first[:date]
    assert_equal '*', first[:flag]
    assert_equal 'Uber', first[:payee]
    assert_equal 'Uber Eats', first[:narration]
    assert_equal '/data/ledger/accounts/AMEX/AMEX 2607.beancount', first[:file]
    assert_equal 325, first[:line]
    # The fixture's first transaction posts to the card first, so this only passes if the
    # postings are reordered: the account of the page, then where the money went.
    assert_equal [
      { account: 'Expenses:Food:Delivery', amount: { 'MXN' => BigDecimal('500.58') }, matched: true },
      { account: 'Liabilities:Amex-Platinum', amount: { 'MXN' => BigDecimal('-500.58') }, matched: false }
    ], first[:postings]
    assert_nil second[:payee]
  end

  def test_journal_keeps_matched_postings_before_unmatched_ones
    rows = with_rledger("cat #{fixture_path('report/journal.json')}") do
      Reports.journal('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 1))
    end

    assert_equal [
      { account: 'Expenses:Food:Restaurants', amount: { 'MXN' => BigDecimal('2133.25') }, matched: true },
      { account: 'Liabilities:Amex-Platinum', amount: { 'MXN' => BigDecimal('-2133.25') }, matched: false }
    ], rows.last[:postings]
  end

  # The bank's description, which a rule or an edit that replaces the narration keeps in source_desc.
  def test_journal_carries_the_original_description_of_a_transaction_that_has_one
    rows = with_rledger("cat #{fixture_path('report/journal.json')}") do
      Reports.journal('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 1))
    end

    assert_equal(['UBER EATS HTTPS://HELP.UB', nil], rows.map { |row| row[:original] })
  end

  # Against the real binary: the fixture cannot show that rledger knows the function.
  def test_rledger_gives_the_source_desc_of_a_transaction
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), <<~BEAN)
        2026-01-01 open Liabilities:AMEX
        2026-01-01 open Expenses:Food

        2026-08-01 * "Uber" "Uber Eats"
          source_desc: "UBER EATS HTTPS://HELP.UB"
          Liabilities:AMEX  -85.00 MXN
          Expenses:Food

        2026-08-02 * "OXXO REFORMA"
          Liabilities:AMEX  -40.00 MXN
          Expenses:Food
      BEAN
      skip 'rledger not installed' unless system("command -v #{Dineritos::Config.rledger} > /dev/null 2>&1")

      rows = Reports.journal('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 31), mxn: false)

      assert_equal(['UBER EATS HTTPS://HELP.UB', nil], rows.sort_by { |row| row[:date] }.map { |row| row[:original] })
    end
  end

  # The tax documents that a transaction names (CfdiLinks), as the file has them.
  def test_rledger_gives_the_cfdi_line_of_a_transaction
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), <<~BEAN)
        2026-01-01 open Liabilities:AMEX
        2026-01-01 open Expenses:Food

        2026-08-01 * "Uber" "Uber Eats"
          cfdi: "aaaaaaaa-0000-4000-8000-000000000001 aaaaaaaa-0000-4000-8000-000000000002"
          Liabilities:AMEX  -85.00 MXN
          Expenses:Food

        2026-08-02 * "OXXO REFORMA"
          Liabilities:AMEX  -40.00 MXN
          Expenses:Food
      BEAN
      skip 'rledger not installed' unless system("command -v #{Dineritos::Config.rledger} > /dev/null 2>&1")

      rows = Reports.journal('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 31), mxn: false)

      assert_equal(['aaaaaaaa-0000-4000-8000-000000000001 aaaaaaaa-0000-4000-8000-000000000002', nil],
                   rows.sort_by { |row| row[:date] }.map { |row| row[:cfdi] })
    end
  end

  # The candidates of a tax document (CfdiCandidates): the postings on the person's own
  # accounts, with the words escaped as the journal's `q`.
  def test_own_postings_asks_for_the_assets_and_the_liabilities
    seen = nil
    json = '{"rows": [["2026-08-01", "Uber", "Eats", "/x/main.beancount", 7, "Liabilities:AMEX", ' \
           '{"cost": null, "units": {"currency": "MXN", "number": "-85.00"}}], ' \
           '["2026-08-01", null, "Nada", "/x/main.beancount", 9, "Assets:X", null]]}'
    rows = Reports.stub(:run, ->(bql) { seen = bql and json }) do
      Reports.stub(:ledger_file, ->(file) { File.basename(file) }) do
        Reports.own_postings(Date.new(2026, 8, 1), Date.new(2026, 8, 31), text: "uber's")
      end
    end

    assert_equal 'SELECT date, payee, narration, filename, lineno, account, position WHERE date >= 2026-08-01 ' \
                 "AND date <= 2026-08-31 AND (payee ~ 'uber.s' OR narration ~ 'uber.s') " \
                 "AND account ~ '^(Assets|Liabilities):'", seen
    assert_equal [{ date: Date.new(2026, 8, 1), text: 'Uber: Eats', file: 'main.beancount', line: 7,
                    account: 'Liabilities:AMEX', amount: BigDecimal('-85'), currency: 'MXN' }], rows
  end

  def test_rledger_gives_the_own_postings_of_the_days
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), <<~BEAN)
        2026-01-01 open Liabilities:AMEX
        2026-01-01 open Expenses:Food

        2026-08-01 * "Uber" "Uber Eats"
          Liabilities:AMEX  -85.00 MXN
          Expenses:Food

        2026-09-02 * "OXXO REFORMA"
          Liabilities:AMEX  -40.00 MXN
          Expenses:Food
      BEAN
      skip 'rledger not installed' unless system("command -v #{Dineritos::Config.rledger} > /dev/null 2>&1")

      rows = Reports.own_postings(Date.new(2026, 8, 1), Date.new(2026, 8, 31))

      assert_equal [{ date: Date.new(2026, 8, 1), text: 'Uber: Uber Eats', file: 'main.beancount', line: 5,
                      account: 'Liabilities:AMEX', amount: BigDecimal('-85'), currency: 'MXN' }], rows
      assert_equal(['OXXO REFORMA'],
                   Reports.own_postings(Date.new(2026, 1, 1), Date.new(2026, 12, 31), text: 'oxxo').map do |row|
                     row[:text]
                   end)
    end
  end

  def test_money_sign_is_positive_when_the_net_worth_of_the_person_goes_up
    assert_equal([1, 1, -1, -1, -1],
                 %w[Assets:BBVA Liabilities:AMEX Expenses:Food Income:Salary Equity:Opening-Balances]
                   .map { |account| Reports.money_sign(account) })
  end

  def test_journal_drops_a_transaction_with_no_matched_posting
    rows = with_rledger("cat #{fixture_path('report/journal.json')}") do
      Reports.journal('Expenses:Food', Date.new(2026, 8, 1), Date.new(2026, 8, 1))
    end

    refute_includes rows.map { |r| r[:narration] }, 'Nomina'
  end

  def test_journal_prefix_does_not_match_a_shorter_sibling_account
    rows = with_rledger("cat #{fixture_path('report/journal.json')}") do
      Reports.journal('Expenses:Foo', Date.new(2026, 8, 1), Date.new(2026, 8, 1))
    end

    assert_empty rows
  end

  def test_journal_with_empty_prefix_keeps_every_transaction_unmatched
    rows = with_rledger("cat #{fixture_path('report/journal.json')}") do
      Reports.journal('', Date.new(2026, 8, 1), Date.new(2026, 8, 1))
    end

    assert_equal 3, rows.length
    salary = rows.last
    assert_equal 3, salary[:postings].length
    assert(salary[:postings].all? { |p| p[:matched] == false })
  end

  def test_journal_parses_array_shaped_rows
    json = {
      columns: %w[id date flag payee narration filename lineno account amount],
      rows: [[2, '2026-08-01', '*', nil, 'Tacos', '/data/ledger/accounts/AMEX/AMEX 2607.beancount', 329,
              'Expenses:Food:Restaurants', { 'units' => { 'currency' => 'MXN', 'number' => '150.00' } }]]
    }.to_json

    rows = with_rledger("echo '#{json}'") { Reports.journal('', Date.new(2026, 8, 1), Date.new(2026, 8, 3)) }

    assert_equal 1, rows.length
    assert_equal Date.new(2026, 8, 1), rows.first[:date]
    assert_equal 329, rows.first[:line]
    assert_nil rows.first[:payee]
    assert_equal({ 'MXN' => BigDecimal('150.00') }, rows.first[:postings].first[:amount])
  end

  def test_journal_parses_the_convert_amount_shape
    json = {
      columns: %w[id date flag payee narration filename lineno account amount],
      rows: [[1, '2026-08-01', '*', 'Uber', 'Uber Eats', '/data/ledger/accounts/AMEX/AMEX 2607.beancount', 325,
              'Expenses:Food:Delivery', { 'currency' => 'MXN', 'number' => '500.58' }]]
    }.to_json

    rows = with_rledger("echo '#{json}'") { Reports.journal('', Date.new(2026, 8, 1), Date.new(2026, 8, 3)) }

    assert_equal({ 'MXN' => BigDecimal('500.58') }, rows.first[:postings].first[:amount])
  end

  def test_journal_files_are_relative_to_a_ledger_behind_a_symlink
    with_symlinked_ledger_dir do |real|
      json = {
        columns: %w[id date flag payee narration filename lineno account amount],
        rows: [[1, '2026-08-01', '*', nil, 'Tacos', "#{real}/accounts/AMEX/AMEX 2607.beancount", 329,
                'Expenses:Food', { 'currency' => 'MXN', 'number' => '150.00' }]]
      }.to_json
      rows = Reports.stub(:capture, ->(*) { [json, '', 0] }) do
        Reports.journal('', Date.new(2026, 8, 1), Date.new(2026, 8, 3))
      end

      assert_equal 'accounts/AMEX/AMEX 2607.beancount', rows.first[:file]
    end
  end

  def test_check_is_empty_when_the_ledger_is_clean
    with_ledger_dir do
      seen = nil
      clean = { diagnostics: [], error_count: 0 }.to_json
      Reports.stub(:capture, ->(*args) { seen = args and [clean, '', 0] }) do
        assert_empty Reports.check
      end

      assert_equal ['check', '--no-cache', '-f', 'json', Dineritos::Config.main_file], seen
    end
  end

  # rledger 0.24's words for a posting to a closed account, in the words of Revisar.
  def test_check_says_when_an_account_closed
    with_ledger_dir do |dir|
      out = JSON.generate(diagnostics: [{ file: File.join(File.realpath(dir), 'main.beancount'), line: 8, end_line: 11,
                                          severity: 'error', code: 'E1003',
                                          message: 'Posting to inactive account Expenses:Food on 2026-03-01 ' \
                                                   '(closed on 2026-02-01)' }])
      errors = Reports.stub(:capture, ->(*) { [out, '', 1] }) { Reports.check }

      assert_equal [{ code: 'E1003', message: 'La categoría Expenses:Food se cerró el 2026-02-01',
                      file: 'main.beancount', line: 8, end_line: 11 }], errors
    end
  end

  def test_check_lists_each_error_once_with_its_relative_location_and_leaves_warnings_out
    with_symlinked_ledger_dir do |real|
      out = File.read(fixture_path('report/check_errors.json')).gsub('/data/ledger', real)
      errors = Reports.stub(:capture, ->(*) { [out, '', 1] }) { Reports.check }

      assert_equal [{ code: 'E1001', message: 'No existe la categoría Expenses:Transportation:Tollz',
                      file: 'accounts/AMEX/AMEX 2607.beancount', line: 325, end_line: 328,
                      account: 'Expenses:Transportation:Tollz' },
                    { code: 'P0012', message: 'parse error: unexpected input',
                      file: 'main.beancount', line: 8, end_line: 11 }], errors
    end
  end

  # The editors, the badge and /errors place it like any other error, and rledger never runs.
  def test_check_of_an_unsafe_ledger_is_one_error_at_its_line
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), %(2020-01-01 open Assets:A\ninclude "/etc/hosts"\n))
      errors = Reports.stub(:capture, ->(*) { flunk 'rledger ran' }) { Reports.check }

      assert_equal [{ code: 'UNSAFE', message: '"/etc/hosts" está fuera del ledger', file: 'main.beancount',
                      line: 2, end_line: 3 }], errors
    end
  end

  # Puma's environment holds the secrets, and rledger reads what a user wrote.
  def test_rledger_gets_no_secret_from_the_environment
    with_env('OPENAI_API_KEY' => 'sk-secret') do
      out, = with_rledger('env') { Reports.capture('check') }

      refute_includes out, 'sk-secret'
      assert_includes out, "PATH=#{ENV.fetch('PATH')}"
    end
  end

  def test_check_raises_with_stderr_when_the_output_is_not_json
    with_ledger_dir do
      error = Reports.stub(:capture, ->(*) { ['', 'cannot read moneys.beancount', 1] }) do
        assert_raises(Reports::Error) { Reports.check }
      end

      assert_equal 'cannot read moneys.beancount', error.message
    end
  end

  def test_check_raises_when_rledger_is_missing
    with_ledger_dir do
      previous = ENV.fetch('RLEDGER', nil)
      ENV['RLEDGER'] = '/nonexistent/rledger'

      assert_raises(Reports::Error) { Reports.check }
    ensure
      previous ? ENV['RLEDGER'] = previous : ENV.delete('RLEDGER')
    end
  end

  def test_worth_is_one_query_of_the_assets_and_the_debts_in_mxn
    seen = []
    Reports.stub(:query, ->(bql) { seen << bql }) { Reports.worth(Date.new(2024, 4, 30)) }

    assert_equal ["SELECT account, SUM(CONVERT(position, 'MXN', 2024-04-30)) AS total WHERE date <= 2024-04-30 " \
                  "AND account ~ '^(Assets|Liabilities)' GROUP BY account"], seen
  end

  def test_balances_zips_the_two_queries_and_filters_by_prefix
    seen = []
    amounts = { rows: [
      ['2026-01-31', 'Assets:BBVA', { 'currency' => 'MXN', 'number' => '100.00' }],
      ['2026-01-31', 'Assets:Other', { 'currency' => 'MXN', 'number' => '50.00' }]
    ] }.to_json
    locations = { rows: [
      ['2026-01-31', '/data/ledger/main.beancount', 10],
      ['2026-01-31', '/data/ledger/main.beancount', 20]
    ] }.to_json
    rows = with_ledger_dir do
      Reports.stub(:capture, lambda { |*args|
        seen << args.last
        out = args.last.include?('#balances') ? amounts : locations
        [out, '', 0]
      }) { Reports.balances('Assets:BBVA', Date.new(2026, 1, 1), Date.new(2026, 1, 31)) }
    end

    assert_includes seen.first,
                    'SELECT date, account, amount FROM #balances WHERE date >= 2026-01-01 AND date <= 2026-01-31'
    assert_includes seen.last,
                    "SELECT date, filename, lineno FROM #entries WHERE type = 'balance' " \
                    'AND date >= 2026-01-01 AND date <= 2026-01-31'
    assert_equal [{ date: Date.new(2026, 1, 31), account: 'Assets:BBVA', amount: { 'MXN' => BigDecimal('100.00') },
                    file: '/data/ledger/main.beancount', line: 10 }], rows
  end

  def test_balances_drops_the_location_on_a_date_mismatch
    amounts = { rows: [['2026-01-31', 'Assets:BBVA', { 'currency' => 'MXN', 'number' => '100.00' }]] }.to_json
    locations = { rows: [['2026-02-01', '/data/ledger/main.beancount', 10]] }.to_json
    rows = with_ledger_dir do
      Reports.stub(:capture, lambda { |*args|
        out = args.last.include?('#balances') ? amounts : locations
        [out, '', 0]
      }) { Reports.balances('Assets:BBVA', Date.new(2026, 1, 1), Date.new(2026, 2, 28)) }
    end

    assert_equal [{ date: Date.new(2026, 1, 31), account: 'Assets:BBVA', amount: { 'MXN' => BigDecimal('100.00') },
                    file: nil, line: nil }], rows
  end

  def test_bql_text_escapes_regex_metacharacters_and_quotes
    assert_equal 'foo\\.bar', Reports.bql_text('foo.bar')
    assert_equal 'o.brien', Reports.bql_text("o'brien")
  end

  def test_tree_adds_parents_with_subtotals_in_tree_order
    rows = Reports.tree({
                          'Expenses:Food:Tacos' => { 'MXN' => BigDecimal('10') },
                          'Expenses:Fees' => { 'MXN' => BigDecimal('1'), 'USD' => BigDecimal('2') },
                          'Expenses:Fees:Legal' => { 'MXN' => BigDecimal('5') },
                          'Expenses:Fees-Extra' => { 'MXN' => BigDecimal('7') }
                        })

    assert_equal(%w[Expenses Expenses:Fees Expenses:Fees:Legal Expenses:Fees-Extra Expenses:Food Expenses:Food:Tacos],
                 rows.map { |r| r[:name] })
    assert_equal({ 'MXN' => BigDecimal('23'), 'USD' => BigDecimal('2') }, rows[0][:amounts])
    assert_equal({ 'MXN' => BigDecimal('6'), 'USD' => BigDecimal('2') }, rows[1][:amounts])
    assert_equal([0, 1, 2, 1, 1, 2], rows.map { |r| r[:depth] })
    assert_equal([true, true, false, false, true, false], rows.map { |r| r[:total] })
  end

  def test_tree_sorts_siblings_by_amount_in_the_report_sign_and_keeps_children_under_parents
    flat = { 'Expenses:Food:Tacos' => { 'MXN' => BigDecimal('10') },
             'Expenses:Fees' => { 'MXN' => BigDecimal('1'), 'USD' => BigDecimal('50') },
             'Expenses:Fees:Legal' => { 'MXN' => BigDecimal('5') },
             'Expenses:Rent' => { 'MXN' => BigDecimal('40') },
             'Income:Salary' => { 'MXN' => BigDecimal('-100') },
             'Income:Tips' => { 'MXN' => BigDecimal('-3') } }

    names = ->(**opts) { Reports.tree(flat, **opts).map { |r| r[:name] }.group_by { |n| n[/\A[^:]+/] } }

    desc = names.call(sort: 'MXN-desc')
    assert_equal %w[Expenses Expenses:Rent Expenses:Food Expenses:Food:Tacos Expenses:Fees Expenses:Fees:Legal],
                 desc['Expenses']
    assert_equal %w[Income Income:Salary Income:Tips], desc['Income']

    asc = names.call(sort: 'MXN-asc')
    assert_equal %w[Expenses Expenses:Fees Expenses:Fees:Legal Expenses:Food Expenses:Food:Tacos Expenses:Rent],
                 asc['Expenses']
    assert_equal %w[Income Income:Tips Income:Salary], asc['Income']

    by_usd = names.call(sort: 'USD-desc')
    assert_equal %w[Expenses Expenses:Fees Expenses:Fees:Legal Expenses:Food Expenses:Food:Tacos Expenses:Rent],
                 by_usd['Expenses']
  end

  def test_tree_sorts_by_name_in_either_direction
    flat = { 'Expenses:Food:Tacos' => { 'MXN' => BigDecimal('10') }, 'Expenses:Fees' => { 'MXN' => BigDecimal('1') } }

    assert_equal(%w[Expenses Expenses:Food Expenses:Food:Tacos Expenses:Fees],
                 Reports.tree(flat, sort: 'name-desc').map { |r| r[:name] })
  end

  def test_tree_leaves_out_accounts_at_zero
    rows = Reports.tree({ 'Assets:Prius' => { 'MXN' => BigDecimal('0') },
                          'Assets:Bank' => { 'MXN' => BigDecimal('5') } })

    assert_equal(%w[Assets Assets:Bank], rows.map { |r| r[:name] })
  end

  # The real binary on a tiny ledger: FIFO lot reduction, a realized gain and a
  # market value from a price directive. Skipped where rustledger is not installed.
  def test_rledger_books_fifo_and_values_at_the_price
    skip 'rledger not installed' unless system(Dineritos::Config.rledger, '--version', out: File::NULL, err: File::NULL)

    with_ledger_dir do |dir|
      FileUtils.cp(fixture_path('report/ledger.beancount'), File.join(dir, 'main.beancount'))
      income = Reports.income(Date.new(2024, 1, 1), Date.new(2024, 12, 31), mxn: false)
      sheet = Reports.balance(Date.new(2024, 4, 30), mxn: false)

      assert_equal Date.new(2024, 1, 1), Reports.first_date
      assert_equal BigDecimal('-100'), income['Income:Gains']['MXN']
      assert_equal BigDecimal('-500'), income['Income:Salary']['MXN']
      assert_equal({ 'USD' => BigDecimal('-20') }, income['Income:Dollars'])
      assert_equal BigDecimal('750'), sheet['Assets:Stock']['MXN']
      assert_equal BigDecimal('1100'), sheet['Assets:Bank']['MXN']
      assert_equal({ 'USD' => BigDecimal('20') }, sheet['Assets:Dollars'])
      assert_equal BigDecimal('-500'), sheet[Reports::EARNINGS]['MXN']
      # 15 ACME at 50 against 5 at 20 and 10 at 30 on the books.
      assert_equal({ 'MXN' => BigDecimal('-350') }, sheet[Reports::UNREALIZED])
      # No cross-currency postings, so the plug is zero in every currency.
      assert sheet[Reports::CONVERSIONS].values.all?(&:zero?)
    end
  end

  # USD at the closing rate of the period (the latest price on or before it),
  # the priced stock at market, and the ticker with no price left as it is.
  def test_rledger_converts_to_mxn_at_the_closing_rate
    skip 'rledger not installed' unless system(Dineritos::Config.rledger, '--version', out: File::NULL, err: File::NULL)

    with_ledger_dir do |dir|
      FileUtils.cp(fixture_path('report/ledger.beancount'), File.join(dir, 'main.beancount'))
      income = Reports.income(Date.new(2024, 1, 1), Date.new(2024, 6, 30))
      sheet = Reports.balance(Date.new(2024, 4, 30))

      assert_equal({ 'MXN' => BigDecimal('-360') }, income['Income:Dollars'])
      assert_equal({ 'MXN' => BigDecimal('340') }, sheet['Assets:Dollars'])
      assert_equal({ 'MXN' => BigDecimal('750') }, sheet['Assets:Stock'])
      assert_equal({ 'NOPRICE' => BigDecimal('3') }, sheet['Assets:Unpriced'])
    end
  end
end
