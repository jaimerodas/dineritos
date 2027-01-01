# frozen_string_literal: true

require 'test_helper'
require 'rack/test'

class CategoriesPageTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  # A clone with no remote.
  Repo = Struct.new(:commits) do
    def commit_and_push(message) = commits << message
    def head = nil
    def origin = nil
  end

  def app = Dineritos::App

  def setup
    @main = File.join(enter_test_ledger, 'main.beancount')
    FileUtils.cp_r(File.join(Dineritos::NewLedger::TEMPLATE, '.'), File.dirname(@main))
    @commits = []
    Dineritos::App.repo = Repo.new(@commits)
  end

  def teardown
    Dineritos::App.repo = nil
    leave_test_ledger
  end

  def opened = File.read(@main).scan(/^2000-01-01 open ((?:Expenses|Income):\S+)$/).flatten - ['Expenses:FIXME']
  def row(name, on: true) = { 'name' => name, 'on' => ('1' if on) }.compact

  def save(expenses, income = [])
    lists = { 'Expenses' => expenses, 'Income' => income }
    post '/categories', category: lists.transform_values { |rows| rows.each_with_index.to_h { |r, i| [i.to_s, r] } }
  end

  # The form as the page shows it, sent without a change.
  def test_the_page_offers_the_common_ones_and_a_save_opens_them
    get '/categories', {}, 'SCRIPT_NAME' => LEDGER_ROOT
    page = last_response.body
    assert_ledger_links(page)
    names = page.scan(/name="(category\S+\[name\])" value="([^"]*)"/)
    fields = names.to_h.merge(page.scan(/name="(category\S+\[on\])" value="1" checked/).to_h { |(name)| [name, '1'] })
    post '/categories', Rack::Utils.build_query(fields)

    assert_equal '/upload', URI(last_response.location).path
    assert_equal Dineritos::Categories::STARTER.values.sum(&:size), opened.size
    assert_includes opened, 'Expenses:Luz-agua-y-gas'
    assert_includes opened, 'Income:Sueldo'
    assert_equal ['Categorías'], @commits
    assert_empty Dineritos::Reports.check
  end

  def test_a_save_takes_what_the_person_changed
    save([row('Súper', on: false), row('Mi depa'), row('mi depa'), row('')], [row('Ventas')])

    assert_equal %w[Expenses:Mi-depa Income:Ventas], opened
  end

  def test_a_bad_name_or_an_empty_list_keeps_what_the_person_typed
    save([row('Mi depa'), row('3 <b>')])

    assert_equal 422, last_response.status
    assert_includes last_response.body, '«3 &lt;b&gt;» no puede ser una categoría'
    assert_includes last_response.body, 'value="Mi depa"'
    save([row('Súper', on: false)])
    assert_includes last_response.body, 'Elige por lo menos una categoría.'
    post '/categories', category: 'x'
    assert_equal 422, last_response.status
    assert_empty opened
    assert_empty @commits
  end

  def test_the_page_is_only_for_a_ledger_without_any
    File.write(Dineritos::Config.accounts_file, "Zeus:\n  beancount_account: Assets:Zeus\n")
    get '/'
    assert_includes last_response.body, 'Faltan tus categorías'
    2.times { save([row('Súper')]) } # a double click

    assert_equal '/', URI(last_response.location).path
    assert_equal %w[Expenses:Súper], opened
    get '/categories'
    assert_equal '/', URI(last_response.location).path
    get '/'
    refute_includes last_response.body, 'Faltan tus categorías'
  end

  # An account with an accent works where the app reads, colors and queries accounts.
  def test_an_accent_in_every_page_of_an_account
    save([row('Súper')])
    File.write(@main, <<~BEANCOUNT, mode: 'a')
      2026-01-01 open Assets:Zeus
      2026-01-02 * "Leche"
        Assets:Zeus  -10.00 MXN
        Expenses:Súper
    BEANCOUNT

    get '/journal', account: 'Expenses:Súper', period: 'all'
    assert_includes last_response.body, 'Leche'
    get '/files/main.beancount'
    assert_includes last_response.body, '<span class="bc-account">Expenses:Súper</span>'
    assert_includes Dineritos::LedgerTools.call('movimientos', 'cuenta' => 'Expenses:Súper', 'desde' => '2026-01-01',
                                                               'hasta' => '2026-01-31'), 'Leche'
    get '/journal', account: "Expenses:Súper'"
    assert_equal 404, last_response.status
  end
end
