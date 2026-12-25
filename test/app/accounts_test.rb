# frozen_string_literal: true

require 'test_helper'
require 'rack/test'
require 'fileutils'

class AccountsTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  class FakeRepo
    attr_reader :messages

    def initialize
      @messages = []
    end

    def commit_and_push(message)
      @messages << message
    end
  end

  class FakeS3
    attr_reader :prefixes
    attr_accessor :entries, :error

    def initialize
      @prefixes = []
      @entries = []
    end

    def list(prefix)
      @prefixes << prefix
      raise Dineritos::S3::Error.new(@error, status: 403) if @error

      @entries
    end
  end

  def setup
    @dir = enter_test_ledger
    File.write(File.join(@dir, 'config', 'accounts.yaml'), <<~YAML)
      # Account Configuration
      # maps keys to accounts

      AMEX:
        beancount_account: "Liabilities:Amex"
        openai_prompt_type: default
      # Alpaca statements, not the advisor PDF
      BBVA TDC:
        beancount_account: "Assets:BBVA"
        # kept for the classifier
        description: "Tarjeta BBVA"
      Openbank:
        closed: true
        beancount_account: "Assets:Openbank"
      CETES:
        beancount_account: "Assets:CETES"
        converter_type: cetes_directo
    YAML

    @repo = FakeRepo.new
    @s3 = FakeS3.new
    Dineritos::App.repo = @repo
    Dineritos::App.s3 = @s3
  end

  def teardown
    leave_test_ledger
    Dineritos::App.repo = nil
    Dineritos::App.s3 = nil
  end

  def app
    Dineritos::App
  end

  # The last two statements of each open account, and the closed ones under them.
  def test_accounts_list_has_the_statements_and_the_settings_of_each_account
    get '/accounts'

    assert_equal 200, last_response.status
    order = ['>Ajustes<', '>AMEX<', '>falta<', 'aria-label="Configuración de AMEX"', 'Cerradas', '>Openbank<']
    positions = order.map { |text| last_response.body.index(text) }
    refute_includes positions, nil, order.zip(positions).inspect
    assert_equal positions.sort, positions, order.zip(positions).inspect
  end

  # A lambda with output tags inside once rendered the whole page four times.
  def test_accounts_list_renders_each_account_once
    get '/accounts'

    assert_equal 1, last_response.body.scan('<h1>').size
    assert_equal 1, last_response.body.scan('>Openbank<').size
  end

  def test_account_page_titles_and_escapes_the_key
    get '/accounts/BBVA%20TDC'

    assert_includes last_response.body, '<title>BBVA TDC</title>'
  end

  def test_accounts_list_escapes_links_for_a_key_with_a_space
    get '/accounts'

    assert_includes last_response.body, '/accounts/BBVA%20TDC"'
    assert_includes last_response.body, '/accounts/BBVA%20TDC/config'
    assert_includes last_response.body, '/accounts/BBVA%20TDC/rules'
  end

  def test_accounts_without_rules_get_no_rules_link
    get '/accounts'
    refute_includes last_response.body, '/accounts/CETES/rules'

    get '/accounts/CETES'
    refute_includes last_response.body, '/accounts/CETES/rules'
  end

  def test_files_link_to_the_full_yaml_editor
    get '/files'

    assert_includes last_response.body, '/accounts/yaml'
  end

  def test_files_are_the_main_file_then_its_includes_outside_accounts
    main = File.basename(Dineritos::Config.main_file)
    File.write(Dineritos::Config.main_file, <<~BEANCOUNT)
      include "prices.beancount"
      include "accounts/AMEX/AMEX 2609.beancount"
    BEANCOUNT
    File.write(File.join(@dir, 'prices.beancount'), %(include "more/rates.beancount"\n))
    FileUtils.mkdir_p(File.join(@dir, 'more'))
    File.write(File.join(@dir, 'more', 'rates.beancount'), '')
    FileUtils.mkdir_p(File.join(@dir, 'accounts', 'AMEX'))
    File.write(File.join(@dir, 'accounts', 'AMEX', 'AMEX 2609.beancount'), '')
    File.write(File.join(@dir, 'ignored.beancount'), '')

    get '/files'

    body = last_response.body
    order = [%(href="/files/#{main}"), 'principal', 'href="/files/prices.beancount"']
    positions = order.map { |text| body.index(text) }
    refute_includes positions, nil, order.zip(positions).inspect
    assert_equal positions.sort, positions
    assert_includes body, 'href="/files/more/rates.beancount"'
    refute_includes body, '/files/accounts/'
    refute_includes body, 'ignored.beancount'
  end

  # The list comes from LedgerFiles, which refuses this ledger; Errores says why.
  def test_files_of_an_unsafe_ledger_are_only_the_yaml
    File.write(Dineritos::Config.main_file, %(include "/etc/hosts"\n))

    get '/files'

    assert_equal 200, last_response.status
    refute_includes last_response.body, 'href="/files/'
    assert_includes last_response.body, 'href="/accounts/yaml"'
  end

  def test_accounts_yaml_editor_shows_the_current_file
    get '/accounts/yaml'

    assert_equal 200, last_response.status
    assert_includes last_response.body, 'AMEX:'
  end

  def test_saving_valid_accounts_yaml_writes_reloads_and_commits
    yaml = <<~YAML
      AMEX:
        beancount_account: "Liabilities:Amex"
      HSBC:
        beancount_account: "Assets:HSBC"
    YAML

    post '/accounts/yaml', content: yaml

    assert_equal 303, last_response.status
    assert Dineritos::Config.accounts.key?('HSBC')
    assert_equal ['accounts.yaml'], @repo.messages
  end

  def test_accounts_yaml_missing_beancount_account_is_rejected
    original = File.read(Dineritos::Config.accounts_file)

    post '/accounts/yaml', content: <<~YAML
      AMEX:
        beancount_account: "Liabilities:Amex"
      HSBC:
        nickname: "sin cuenta"
    YAML

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'HSBC'
    assert_equal original, File.read(Dineritos::Config.accounts_file)
    assert_empty @repo.messages
  end

  # Config.accounts would hide that key, so the editor says so instead of saving it.
  def test_accounts_yaml_with_a_key_that_could_leave_the_ledger_is_rejected
    original = File.read(Dineritos::Config.accounts_file)

    post '/accounts/yaml', content: <<~YAML
      AMEX:
        beancount_account: "Liabilities:Amex"
      "../HSBC":
        beancount_account: "Assets:HSBC"
    YAML

    assert_equal 422, last_response.status
    assert_includes last_response.body, "#{Rack::Utils.escape_html('../HSBC')}: clave inválida"
    assert_equal original, File.read(Dineritos::Config.accounts_file)
    assert_empty @repo.messages
  end

  def test_account_page_lists_pdfs_newest_period_first
    @s3.entries = [
      { key: 'frijolero/accounts/BBVA TDC/BBVA TDC 2507.pdf', size: 120_000, last_modified: Time.new(2025, 8, 1) },
      { key: 'frijolero/accounts/BBVA TDC/BBVA TDC 2508.pdf', size: 130_000, last_modified: Time.new(2025, 9, 1) },
      { key: 'frijolero/accounts/BBVA TDC/AMEX 2508.pdf', size: 140_000, last_modified: Time.new(2025, 9, 1) }
    ]
    beancount_path = Dineritos::Config.statement_path('BBVA TDC', '2508', 'beancount')
    FileUtils.mkdir_p(File.dirname(beancount_path))
    File.write(beancount_path, '')

    get '/accounts/BBVA%20TDC'

    assert_equal 200, last_response.status
    assert_equal ['frijolero/accounts/BBVA TDC/'], @s3.prefixes
    assert_operator last_response.body.index('agosto 2025'), :<, last_response.body.index('julio 2025')
    assert_includes last_response.body, '/accounts/BBVA%20TDC/2508/pdf'
    assert_includes last_response.body, '/accounts/BBVA%20TDC/2507/pdf'
    assert_includes last_response.body, '/accounts/BBVA%20TDC/2508"'
    refute_includes last_response.body, '/accounts/BBVA%20TDC/2507"'
    assert_includes last_response.body, 'sin procesar'
  end

  def test_account_page_writes_the_size_of_a_pdf_in_kb_and_in_mb
    @s3.entries = [
      { key: 'frijolero/accounts/AMEX/AMEX 2507.pdf', size: 120_000, last_modified: Time.new(2025, 8, 1) },
      { key: 'frijolero/accounts/AMEX/AMEX 2508.pdf', size: 1_600_000, last_modified: Time.new(2025, 9, 1) }
    ]

    get '/accounts/AMEX'

    assert_includes last_response.body, "120\u00a0KB"
    assert_includes last_response.body, "1.6\u00a0MB"
    refute_includes last_response.body, '\u00a0'
  end

  def test_account_page_fills_missing_periods_up_to_the_last_closed_one
    @s3.entries = [
      { key: 'frijolero/accounts/AMEX/AMEX 2604.pdf', size: 120_000, last_modified: Time.new(2026, 5, 1) },
      { key: 'frijolero/accounts/AMEX/AMEX 2606.pdf', size: 130_000, last_modified: Time.new(2026, 7, 1) }
    ]

    Date.stub(:today, Date.new(2026, 9, 6)) { get '/accounts/AMEX' }

    body = last_response.body
    assert_equal 200, last_response.status
    months = Dineritos::Period::MONTHS.join('|')
    expected = ['agosto 2026', 'julio 2026', 'junio 2026', 'mayo 2026', 'abril 2026']
    assert_equal expected, body.scan(/(?:#{months}) 20\d\d/)
    assert_equal 3, body.scan('falta').size
    assert_includes body, 'href="/upload"'
    refute_includes body, 'septiembre 2026'
    refute_includes body, 'marzo 2026'
  end

  def test_account_page_keeps_a_pdf_newer_than_the_last_closed_period
    @s3.entries = [{ key: 'frijolero/accounts/AMEX/AMEX 2609.pdf', size: 1, last_modified: Time.new(2026, 9, 5) }]

    Date.stub(:today, Date.new(2026, 9, 6)) { get '/accounts/AMEX' }

    assert_includes last_response.body, 'septiembre 2026'
    refute_includes last_response.body, 'falta'
  end

  def test_account_page_missing_periods_respect_the_cutoff_day
    File.write(File.join(@dir, 'config', 'accounts.yaml'), <<~YAML)
      AMEX:
        beancount_account: "Liabilities:Amex"
        cutoff_day: 10
    YAML
    @s3.entries = [{ key: 'frijolero/accounts/AMEX/AMEX 2605.pdf', size: 1, last_modified: Time.new(2026, 6, 1) }]

    # Closed on Aug 10, so the newest statement is July's; August has not closed yet.
    Date.stub(:today, Date.new(2026, 9, 6)) { get '/accounts/AMEX' }

    assert_includes last_response.body, 'julio 2026'
    assert_includes last_response.body, 'junio 2026'
    refute_includes last_response.body, 'agosto 2026'
  end

  def test_a_closed_account_misses_only_the_periods_between_its_pdfs
    @s3.entries = %w[2604 2606].map do |period|
      { key: "frijolero/accounts/Openbank/Openbank #{period}.pdf", size: 1, last_modified: Time.new(2026, 7, 1) }
    end

    Date.stub(:today, Date.new(2026, 9, 6)) { get '/accounts/Openbank' }

    months = Dineritos::Period::MONTHS.join('|')
    assert_equal ['junio 2026', 'mayo 2026', 'abril 2026'], last_response.body.scan(/(?:#{months}) 20\d\d/)
    assert_equal 1, last_response.body.scan('>falta<').size
  end

  def test_account_page_with_no_pdfs
    @s3.entries = []

    get '/accounts/AMEX'

    assert_equal 200, last_response.status
    assert_includes last_response.body, 'No hay PDFs de esta cuenta'
  end

  def test_account_page_shows_a_s3_error
    @s3.error = 'boom'

    get '/accounts/AMEX'

    assert_equal 502, last_response.status
    assert_includes last_response.body, 'boom'
  end

  def test_unknown_account_page_404s
    get '/accounts/Nope'

    assert_equal 404, last_response.status
  end

  def test_account_config_editor_shows_only_that_accounts_block
    get '/accounts/BBVA%20TDC/config'

    assert_equal 200, last_response.status
    assert_includes last_response.body, 'BBVA TDC:'
    assert_includes last_response.body, 'kept for the classifier'
    refute_includes last_response.body, 'AMEX:'
    refute_includes last_response.body, 'Openbank:'
    assert_includes last_response.body, 'action="/accounts/BBVA%20TDC/config"'
  end

  def test_saving_a_valid_account_block_splices_it_back_and_commits
    block = <<~YAML
      BBVA TDC:
        beancount_account: "Liabilities:BBVA"
        description: "Tarjeta BBVA"
    YAML

    post '/accounts/BBVA%20TDC/config', content: block

    assert_equal 303, last_response.status
    assert_includes last_response.headers['Location'], '/accounts/BBVA%20TDC/config?saved=1'
    assert_equal 'Liabilities:BBVA', Dineritos::Config.accounts['BBVA TDC']['beancount_account']
    expected = <<~YAML
      # Account Configuration
      # maps keys to accounts

      AMEX:
        beancount_account: "Liabilities:Amex"
        openai_prompt_type: default
      # Alpaca statements, not the advisor PDF
      BBVA TDC:
        beancount_account: "Liabilities:BBVA"
        description: "Tarjeta BBVA"
      Openbank:
        closed: true
        beancount_account: "Assets:Openbank"
      CETES:
        beancount_account: "Assets:CETES"
        converter_type: cetes_directo
    YAML
    assert_equal expected, File.read(Dineritos::Config.accounts_file)
    assert_equal ['accounts BBVA TDC'], @repo.messages
  end

  def test_saving_an_invalid_account_block_is_rejected
    original = File.read(Dineritos::Config.accounts_file)

    post '/accounts/BBVA%20TDC/config', content: "BBVA TDC:\n  beancount_account: [unclosed"

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'YAML inválido'
    assert_equal original, File.read(Dineritos::Config.accounts_file)
    assert_empty @repo.messages
  end

  def test_saving_a_block_with_a_renamed_key_is_rejected
    original = File.read(Dineritos::Config.accounts_file)

    post '/accounts/BBVA%20TDC/config', content: "HSBC:\n  beancount_account: \"Assets:HSBC\"\n"

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'debe definir solo BBVA TDC'
    assert_equal original, File.read(Dineritos::Config.accounts_file)
  end

  def test_saving_a_block_without_beancount_account_is_rejected
    original = File.read(Dineritos::Config.accounts_file)

    post '/accounts/BBVA%20TDC/config', content: "BBVA TDC:\n  description: \"x\"\n"

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'falta beancount_account'
    assert_equal original, File.read(Dineritos::Config.accounts_file)
  end

  def test_unknown_account_config_404s
    get '/accounts/Nope/config'
    assert_equal 404, last_response.status

    post '/accounts/Nope/config', content: "Nope:\n  beancount_account: \"x\"\n"
    assert_equal 404, last_response.status
  end

  # --- New account form ---

  def test_new_account_form_lists_the_prompt_types_except_classify
    get '/accounts/new'

    assert_equal 200, last_response.status
    assert_includes last_response.body, '<option value="bbva">'
    assert_includes last_response.body, '<option value="default" selected>'
    refute_includes last_response.body, '<option value="classify">'
  end

  def test_accounts_list_links_to_the_new_account_form
    get '/accounts'

    assert_includes last_response.body, '/accounts/new'
  end

  def test_without_s3_variables_the_pdfs_live_on_disk
    Dineritos::App.s3 = nil
    pdf = File.join(Dir.mktmpdir, 'x.pdf')
    File.write(pdf, 'pdf')

    without_env(*Dineritos::S3::ENV_KEYS) do
      assert_kind_of Dineritos::LocalPdfs, Dineritos::App.s3
      Dineritos::App.s3.put(Dineritos::Config.pdf_key('AMEX', '2608'), pdf)
      get '/accounts/AMEX'
    end

    assert_equal 200, last_response.status
    assert_includes last_response.body, 'href="/accounts/AMEX/2608/pdf"'
    assert_path_exists File.join(Dineritos::Config.pdfs_dir, 'frijolero/accounts/AMEX/AMEX 2608.pdf')
    without_env(*Dineritos::S3::ENV_KEYS) { get '/accounts/AMEX/2608/pdf' }
    assert_equal 302, last_response.status
    assert_equal 'http://example.org/pdfs/frijolero/accounts/AMEX/AMEX%202608.pdf', last_response.headers['Location']
  ensure
    Dineritos::App.s3 = nil
  end

  # Under /l/<id>/ every link of these pages carries the prefix.
  def test_account_pages_link_inside_the_ledger
    @s3.entries = %w[2506 2508].map do |period|
      { key: "frijolero/accounts/BBVA TDC/BBVA TDC #{period}.pdf", size: 1, last_modified: Time.new(2025, 9, 1) }
    end
    beancount = Dineritos::Config.statement_path('BBVA TDC', '2508', 'beancount')
    FileUtils.mkdir_p(File.dirname(beancount))
    File.write(beancount, '')
    File.write(Dineritos::Config.main_file, %(include "prices.beancount"\n))
    File.write(File.join(@dir, 'prices.beancount'), '')

    { '/files' => 'principal', '/accounts' => 'Ajustes', '/accounts/BBVA%20TDC' => 'sin procesar',
      '/accounts/new' => 'Cancelar' }.each do |path, text|
      get path, {}, 'SCRIPT_NAME' => LEDGER_ROOT

      assert_includes last_response.body, text, path
      assert_ledger_links(last_response.body)
    end
  end

  def test_with_every_s3_variable_the_pdfs_go_to_s3
    Dineritos::App.s3 = nil

    with_env(s3_env) { assert_kind_of Dineritos::S3, Dineritos::App.s3 }
  ensure
    Dineritos::App.s3 = nil
  end

  def test_with_some_s3_variables_the_page_names_the_missing_ones
    Dineritos::App.s3 = nil

    with_env(s3_env.merge('S3_KEY' => nil)) { get '/accounts/AMEX' }

    assert_equal 502, last_response.status
    assert_includes last_response.body, 'faltan S3_KEY'
  ensure
    Dineritos::App.s3 = nil
  end

  def test_pdfs_route_serves_a_local_pdf_and_nothing_else
    Dineritos::App.s3 = nil
    pdf = File.join(Dir.mktmpdir, 'x.pdf')
    File.write(pdf, '%PDF-1.4')

    without_env(*Dineritos::S3::ENV_KEYS) do
      Dineritos::App.s3.put(Dineritos::Config.pdf_key('AMEX', '2608'), pdf)
      get '/pdfs/frijolero/accounts/AMEX/AMEX%202608.pdf'
      assert_equal 200, last_response.status
      assert_equal '%PDF-1.4', last_response.body
      assert_equal 'application/pdf', last_response.content_type

      get '/pdfs/frijolero/accounts/AMEX/AMEX%202609.pdf'
      assert_equal 404, last_response.status
      get '/pdfs/..%2Fx.pdf'
      assert_equal 404, last_response.status
    end
  ensure
    Dineritos::App.s3 = nil
  end

  def test_creating_an_account_appends_the_block_the_open_line_and_commits
    post '/accounts/new', new_account_params

    assert_equal 303, last_response.status
    assert_equal 'http://example.org/upload', last_response.headers['Location']

    yaml = File.read(File.join(@dir, 'config', 'accounts.yaml'))
    assert_includes yaml, '# kept for the classifier'
    assert_equal 'Assets:HSBC', Dineritos::Config.accounts['HSBC']['beancount_account']
    assert_equal 'Cuenta HSBC', Dineritos::Config.accounts['HSBC']['description']
    assert_equal 'default', Dineritos::Config.accounts['HSBC']['openai_prompt_type']
    assert_equal 15, Dineritos::Config.accounts['HSBC']['cutoff_day']
    assert_equal "2026-09-01 open Assets:HSBC\n", File.read(File.join(@dir, 'main.beancount'))
    assert_equal ['cuenta HSBC'], @repo.messages
  end

  def test_creating_an_account_keeps_an_existing_open_line
    File.write(File.join(@dir, 'account_opens.beancount'), "2024-01-01 open Assets:BBVA\n2025-01-01 open Assets:HSBC\n")

    post '/accounts/new', new_account_params

    assert_equal 303, last_response.status
    assert_equal "2024-01-01 open Assets:BBVA\n2025-01-01 open Assets:HSBC\n",
                 File.read(File.join(@dir, 'account_opens.beancount'))
  end

  def test_creating_an_account_appends_the_open_line_after_a_file_without_a_final_newline
    File.write(File.join(@dir, 'account_opens.beancount'), '2024-01-01 open Assets:BBVA')

    post '/accounts/new', new_account_params

    assert_equal "2024-01-01 open Assets:BBVA\n2026-09-01 open Assets:HSBC\n",
                 File.read(File.join(@dir, 'account_opens.beancount'))
  end

  def test_creating_an_account_without_cutoff_day_leaves_it_out
    post '/accounts/new', new_account_params(cutoff_day: '')

    assert_equal 303, last_response.status
    refute Dineritos::Config.accounts['HSBC'].key?('cutoff_day')
  end

  def test_creating_an_account_with_an_existing_key_is_rejected
    post '/accounts/new', new_account_params(key: 'AMEX')

    assert_rejected 'AMEX ya existe'
  end

  def test_creating_an_account_whose_key_ends_in_a_period_is_rejected
    post '/accounts/new', new_account_params(key: 'HSBC 2026')

    assert_rejected 'La clave no puede terminar en cuatro dígitos'
  end

  # The key becomes a directory of the ledger.
  def test_creating_an_account_with_a_key_that_could_leave_the_ledger_is_rejected
    ['../HSBC', '..'].each do |key|
      post '/accounts/new', new_account_params(key: key)

      assert_rejected "#{Rack::Utils.escape_html(key)}: clave inválida"
    end
  end

  def test_creating_an_account_with_a_bad_beancount_account_is_rejected
    post '/accounts/new', new_account_params(beancount_account: 'hsbc')

    assert_rejected 'Cuenta Beancount inválida'
  end

  def test_creating_an_account_with_a_bad_cutoff_day_is_rejected
    post '/accounts/new', new_account_params(cutoff_day: '32')

    assert_rejected 'El día de corte va de 1 a 31'
  end

  def test_creating_an_account_with_a_bad_date_is_rejected
    post '/accounts/new', new_account_params(opened_on: 'ayer')

    assert_rejected 'Fecha de apertura inválida'
  end

  def test_creating_an_account_with_an_unknown_prompt_type_is_rejected
    post '/accounts/new', new_account_params(openai_prompt_type: 'nope')

    assert_rejected 'Tipo de prompt desconocido'
  end

  def test_new_account_form_puts_default_first_and_explains_it
    get '/accounts/new'

    assert_match(/<option value="default" selected>.*<option value="alpaca">/m, last_response.body)
    assert_includes last_response.body, 'Para un banco o una tarjeta, <code>default</code>'
  end

  def test_new_account_form_offers_the_ledgers_asset_and_liability_accounts
    File.write(File.join(@dir, 'main.beancount'), <<~BEAN)
      2020-01-01 open Assets:Banco:Nomina
      2020-01-01 open Liabilities:TDC:Banorte
      2020-01-01 open Expenses:Comida
    BEAN

    get '/accounts/new'

    assert_includes last_response.body, 'list="ledger-accounts"'
    assert_includes last_response.body, '<option value="Assets:Banco:Nomina">'
    assert_includes last_response.body, '<option value="Liabilities:TDC:Banorte">'
    refute_includes last_response.body, 'Expenses:Comida'
  end

  private

  def new_account_params(**overrides)
    { key: 'HSBC', description: 'Cuenta HSBC', beancount_account: 'Assets:HSBC', openai_prompt_type: 'default',
      cutoff_day: '15', opened_on: '2026-09-01' }.merge(overrides)
  end

  def assert_rejected(message)
    assert_equal 422, last_response.status
    assert_includes last_response.body, message
    refute Dineritos::Config.accounts.key?('HSBC')
    refute File.exist?(File.join(@dir, 'main.beancount'))
    assert_empty @repo.messages
  end
end
