# frozen_string_literal: true

require 'test_helper'
require 'rack/test'

# The menu, and the first row of each page.
class NavTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  class FakeS3
    def list(_prefix) = []
  end

  def app = Dineritos::App

  def setup
    @dir = enter_db_ledger
    FileUtils.mkdir_p(File.join(@dir, 'config', 'rules'))
    File.write(File.join(@dir, 'config', 'accounts.yaml'), "AMEX:\n  beancount_account: \"Liabilities:Amex\"\n")
    File.write(File.join(@dir, 'config', 'rules', 'AMEX.yaml'), "start_with: {}\n")
    beancount = Dineritos::Config.statement_path('AMEX', '2608', 'beancount')
    FileUtils.mkdir_p(File.dirname(beancount))
    File.write(beancount, '')
    File.write(Dineritos::Config.main_file, '')
    Dineritos::App.s3 = FakeS3.new
    Dineritos::App.jobs = Dineritos::Jobs.new(log_path: File.join(@dir, 'jobs.jsonl'))
    Dineritos::App.inbox = Dineritos::Inbox.new(File.join(@dir, 'incoming'))
  end

  def teardown
    leave_test_ledger
    Dineritos::App.s3 = nil
    Dineritos::App.jobs = nil
    Dineritos::App.inbox = nil
  end

  PAGES = { '/' => %w[Dashboard /], '/upload' => %w[Subidas /inbox], '/inbox' => %w[Subidas /inbox],
            '/files' => %w[Archivos /files], '/files/main.beancount' => %w[Archivos /files],
            '/accounts/yaml' => %w[Archivos /files] }.merge(
              %w[/accounts /accounts/new /accounts/AMEX /accounts/AMEX/2608 /accounts/AMEX/config
                 /accounts/AMEX/rules].to_h { |path| [path, %w[Cuentas /accounts]] }
            ).freeze

  def test_menu_marks_the_entry_of_each_page
    PAGES.each do |path, (name, href)|
      get path

      assert_equal 200, last_response.status, path
      assert_match(/<a href="#{href}" aria-current="page">#{name}\b/, last_response.body, path)
      assert_equal 1, last_response.body.scan('aria-current="page"').size, path
    end
  end

  # The app writes `option "title"` for the other tools and never reads it.
  def test_the_ledger_name_is_under_the_wordmark_and_in_the_page_title
    File.write(File.join(@dir, 'main.beancount'), %(option "title" "Del archivo"\n))
    Dineritos::Ledger.update('test', name: 'Casa <Rodas>')
    Dineritos::Ledger.current = Dineritos::Ledger.find('test')

    get '/'

    assert_match %r{<span>Dineritos</span></p>\s*<p class="ledger">Casa &lt;Rodas&gt;</p>}, last_response.body
    assert_includes last_response.body, '<title>Casa &lt;Rodas&gt;</title>'
    refute_includes last_response.body, 'Del archivo'
  end

  def test_dashboard_without_accounts_points_at_the_new_account_form
    File.write(File.join(@dir, 'config', 'accounts.yaml'), '')

    get '/'

    assert_includes last_response.body, 'No hay cuentas.'
    assert_includes last_response.body, 'href="/accounts/new"'
    refute_includes last_response.body, '<table'
  end

  def test_dashboard_without_accounts_links_inside_the_ledger
    File.write(File.join(@dir, 'config', 'accounts.yaml'), '')

    get '/', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_includes last_response.body, %(href="#{LEDGER_ROOT}/accounts/new")
    assert_ledger_links(last_response.body)
  end

  class OneError
    def check = [{ code: 'E1001', message: 'x', file: 'main.beancount', line: 1, end_line: 1 }]
  end

  # Under /l/<id>/ each link carries the prefix, while the marks still compare the plain path.
  def test_menu_and_first_row_link_inside_the_ledger
    Dineritos::App.reports = OneError.new
    get '/accounts/new', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    body = last_response.body
    assert_includes body, %(<a href="#{LEDGER_ROOT}/">Dashboard)
    assert_includes body, %(<a href="#{LEDGER_ROOT}/errors">Errores)
    assert_includes body, %(<a href="#{LEDGER_ROOT}/accounts" aria-current="page">Cuentas</a>)
    assert_includes body, %(<div class="account-nav"><a href="#{LEDGER_ROOT}/accounts">‹ Cuentas</a></div>)
    assert_includes body, '<form method="post" action="/logout">'
    assert_ledger_links(body)
  ensure
    Dineritos::App.reports = nil
  end

  def test_accounts_page_without_accounts_says_so
    File.write(File.join(@dir, 'config', 'accounts.yaml'), '')

    get '/accounts'

    assert_includes last_response.body, 'No hay cuentas.'
    assert_equal 1, last_response.body.scan('href="/accounts/new"').size, 'only the button of the first row'
  end

  # The Bitácora is a part of Subidas now: a bookmark still works.
  def test_the_old_bitacora_goes_to_subidas
    get '/jobs', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_equal "#{LEDGER_ROOT}/inbox", URI(last_response.location).path
  end

  # The dividers are words, not links.
  def test_menu_has_its_groups_the_settings_and_salir
    get '/accounts', {}, 'SCRIPT_NAME' => LEDGER_ROOT, 'dineritos.user' => owner

    words = menu.scan(/<(?:p|a href="[^"]+"(?: aria-current="page")?|button type="submit")>([^<]+)/)
    assert_equal ['Dashboard', 'Finanzas', 'Estado de resultados', 'Balance general', 'Diario', 'Facturas',
                  'Documentos', 'Cuentas', 'Subidas', 'Archivos', 'Configuración', 'Salir'], words.flatten.map(&:strip)
    assert_equal %w[Finanzas Documentos], menu.scan(%r{<p>(.*?)</p>}).flatten
    assert_includes menu, '<form method="post" action="/logout">'
    assert_equal 1, last_response.body.scan('action="/logout"').size, 'Salir only in the menu'
    refute_includes menu, 'href="/l/test/"', 'one ledger: nothing to switch to'
    assert_ledger_links(last_response.body)
  end

  # An own repo that is not connected yet has no pages: its link finishes it.
  def test_ledger_menu_switches_between_two_ledgers_or_more
    other = Dineritos::Ledger.create(owner_id: owner.id, name: 'Negocio')
    FileUtils.mkdir_p(other.repo_dir)
    unconnected = Dineritos::Ledger.create(owner_id: owner.id, name: 'Mío')

    get '/', {}, 'dineritos.user' => owner

    assert_includes menu, '<a href="/l/test/" aria-current="true">Prueba</a>'
    assert_includes menu, %(<a href="/l/#{other.id}/">Negocio</a>)
    assert_includes menu, %(<a href="/ledgers/#{unconnected.id}/connect">Mío</a>)
  end

  # Each count is beside its name. The button has the sum, and the Dashboard already has the uploads.
  def test_menu_counts_what_waits
    get '/'
    waiting = last_response.body.scan('<p class="status missing">').size

    assert_operator waiting, :>, 0, 'the statement of a month is missing'
    assert_includes menu, %(Dashboard <span class="count">#{waiting}</span>)
    refute_includes menu, 'Errores'

    Dineritos::App.reports = OneError.new
    Dineritos::App.inbox.add(__FILE__, 'x.pdf')
    get '/files'

    assert_includes menu, %(Dashboard <span class="count">#{waiting + 1}</span>)
    assert_includes menu, 'Subidas <span class="count">1</span>'
    assert_includes menu, 'Errores <span class="count">1</span>'
    assert_match %r{class="burger".*?</svg>\s*<span class="count">#{waiting + 2}</span>}m, last_response.body
  ensure
    Dineritos::App.reports = nil
  end

  # The menu reads each account and statement on each page, and one that is broken must not take
  # down the page that repairs it.
  def test_a_broken_account_leaves_the_menu_without_counts
    File.write(File.join(@dir, 'config', 'accounts.yaml'), "AMEX:\n  cutoff_day: fin\n")

    ['/accounts/yaml', '/errors'].each do |path|
      _, log = capture_io { get path }

      assert_equal 200, last_response.status, path
      assert_match(/menú/, log)
      refute_includes menu, 'class="count"'
    end
  end

  def test_the_menu_leads_to_the_settings
    get '/'

    assert_includes menu, '<a href="/ledger">Configuración</a>'
    refute_includes menu, 'Volver'
  end

  # In Configuración its own menu takes the place of the menu of the app.
  def test_the_settings_have_their_own_menu
    { '/ledger' => 'General', '/ledger/repo' => 'Repositorio', '/tokens' => 'Conexiones' }.each do |path, name|
      get path, {}, 'dineritos.user' => owner

      assert_equal ['‹ Volver', 'General', 'Repositorio', 'Conexiones', 'Mi cuenta', 'Uso del modelo', 'Ledgers',
                    'Usuarios'], menu.scan(%r{<a [^>]*>(.*?)</a>}).flatten, path
      assert_equal ["#{path}\" aria-current=\"page\">#{name}"],
                   menu.scan(/<a href="([^"]*" aria-current="page">[^<]*)/).flatten, path
      assert_includes menu, '<a href="/">‹ Volver</a>', path
    end
  end

  def test_only_an_admin_has_the_users_in_the_settings
    get '/ledger', {}, 'dineritos.user' => owner.with(role: 'user')

    refute_includes last_response.body, 'href="/admin"'
  end

  # [the first row's name, its views] of the page. The names of the menu are not repeated there.
  def first_row
    row = last_response.body[%r{<div class="title">.*?</div>}m]
    [row[%r{<h1>(.*?)</h1>}, 1], row.scan(%r{<a [^>]*>(.*?)</a>}).flatten]
  end

  def test_the_first_row_has_the_name_of_the_page_and_its_action
    { '/accounts' => ['Cuentas', ['Nueva cuenta']], '/inbox' => ['Subidas', ['Subir PDF']],
      '/files' => ['Archivos', []], '/facturas' => ['Facturas', ['Año fiscal', 'CFDIs', 'Por ligar']],
      '/patrimonio' => ['Balance general', %w[Resumen Tabla]] }.each do |path, row|
      get path

      assert_equal row, first_row, path
    end
  end

  # Never yellow: the PDFs come from the Shortcut of the phone.
  def test_the_upload_is_a_plain_button
    get '/inbox'

    assert_includes last_response.body, '<a class="button" href="/upload">Subir PDF</a>'
  end

  def test_without_accounts_the_dashboard_offers_the_first_one
    File.delete(File.join(@dir, 'config', 'accounts.yaml'))

    get '/'

    assert_includes last_response.body, '<a class="button primary" href="/accounts/new">Dar de alta la primera</a>'
    refute_includes last_response.body, 'href="/upload"'
  end

  def test_a_page_one_level_down_leads_back_to_its_entry
    job = Dineritos::App.jobs.push(label: 'AMEX 2608') { nil }
    { '/accounts/new' => '/accounts">‹ Cuentas', '/upload' => '/inbox">‹ Subidas',
      "/jobs/#{job.id}" => '/inbox">‹ Subidas',
      '/accounts/yaml' => '/files">‹ Archivos', '/files/main.beancount' => '/files">‹ Archivos' }.each do |path, back|
      get path

      assert_includes last_response.body, %(<div class="account-nav"><a href="#{back}</a></div>), path
    end
  end

  TABS = { '/accounts/AMEX' => 'Estados', '/accounts/AMEX/2608' => 'Estados',
           '/accounts/AMEX/config' => 'Configuración', '/accounts/AMEX/rules' => 'Reglas' }.freeze
  TAB_HREFS = { 'Estados' => '/accounts/AMEX', 'Configuración' => '/accounts/AMEX/config',
                'Reglas' => '/accounts/AMEX/rules' }.freeze

  def test_account_pages_share_the_account_heading_and_tabs
    TABS.each do |path, tab|
      get path

      body = last_response.body
      assert_equal 200, last_response.status, path
      assert_equal ['<h1>AMEX</h1>'], body.scan(%r{<h1>.*?</h1>}), path
      assert_includes body, '<div class="account-nav"><a href="/accounts">‹ Cuentas</a>', path
      assert_includes body, %(<a href="#{TAB_HREFS[tab]}" aria-current="true">#{tab}</a>), path
      # The entry of the menu and the account's tab; a statement's own views are a level below.
      assert_equal 2, body.sub(%r{<nav [^>]*"Vistas">.*?</nav>}m, '').scan('aria-current=').size, path
    end
  end

  def test_statement_page_has_the_period_in_its_menu
    get '/accounts/AMEX/2608'

    assert_includes last_response.body, '<option value="2608" selected>agosto 2026</option>'
    assert_includes last_response.body, '<title>AMEX agosto 2026</title>'
  end

  def test_an_account_without_rules_has_no_reglas_tab
    File.write(File.join(@dir, 'config', 'accounts.yaml'), <<~YAML)
      AMEX:
        beancount_account: "Assets:A"
        converter_type: fintual
    YAML

    get '/accounts/AMEX'

    refute_includes last_response.body, 'Reglas'
  end

  def test_a_period_route_never_captures_config_or_rules
    get '/accounts/AMEX/25-08'

    assert_equal 404, last_response.status
  end

  private

  # The owner of the test ledger, an admin, as Login puts the user in env.
  def owner = Dineritos::Users.find_by_email('admin@example.com')

  def menu = last_response.body[%r{<nav aria-label="Menú">.*?</nav>}m].to_s
end
