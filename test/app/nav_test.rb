# frozen_string_literal: true

require 'test_helper'
require 'rack/test'

# The menu and the secondary nav of Cuentas.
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
            '/jobs' => %w[Subidas /inbox] }.merge(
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
  def test_brand_and_page_title_are_the_ledger_name
    File.write(File.join(@dir, 'main.beancount'), %(option "title" "Del archivo"\n))
    Dineritos::Ledger.update('test', name: 'Casa <Rodas>')
    Dineritos::Ledger.current = Dineritos::Ledger.find('test')

    get '/'

    assert_match %r{<p class="brand">.*<span>Casa &lt;Rodas&gt;</span></p>}, last_response.body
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
  def test_menu_and_title_row_link_inside_the_ledger
    Dineritos::App.reports = OneError.new
    get '/accounts/new', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    body = last_response.body
    assert_includes body, %(<a href="#{LEDGER_ROOT}/">Dashboard)
    assert_includes body, %(<a href="#{LEDGER_ROOT}/errors">Errores)
    assert_includes body, %(<a href="#{LEDGER_ROOT}/accounts" aria-current="page">Cuentas</a>)
    assert_includes body, %(<a href="#{LEDGER_ROOT}/accounts" aria-current="true">Cuentas</a>)
    assert_includes body, '<form method="post" action="/logout">'
    assert_ledger_links(body)
  ensure
    Dineritos::App.reports = nil
  end

  def test_accounts_page_without_accounts_says_so
    File.write(File.join(@dir, 'config', 'accounts.yaml'), '')

    get '/accounts'

    assert_includes last_response.body, 'No hay cuentas.'
    assert_equal 1, last_response.body.scan('href="/accounts/new"').size, 'only the button of the header'
  end

  def test_jobs_page_without_jobs_says_so
    get '/jobs'

    assert_includes last_response.body, 'Todavía no hay corridas.'
    refute_includes last_response.body, '<table'
  end

  # The dividers are words, not links.
  def test_menu_has_its_groups_the_settings_and_salir
    get '/accounts', {}, 'SCRIPT_NAME' => LEDGER_ROOT, 'dineritos.user' => owner

    words = menu.scan(/<(?:p|a href="[^"]+"(?: aria-current="page")?|button type="submit")>([^<]+)/)
    assert_equal ['Dashboard', 'Finanzas', 'Estado de resultados', 'Balance general', 'Diario', 'Facturas',
                  'Documentos', 'Cuentas', 'Subidas', 'Configuración', 'Salir'], words.flatten.map(&:strip)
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

  # The button has the sum, and each count is beside its name.
  def test_menu_counts_what_waits
    get '/'
    waiting = last_response.body.scan('class="status missing"').size

    assert_operator waiting, :>, 0, 'the statement of a month is missing'
    assert_includes menu, %(Dashboard <span class="count">#{waiting}</span>)
    refute_includes menu, 'Errores'

    Dineritos::App.reports = OneError.new
    Dineritos::App.inbox.add(__FILE__, 'x.pdf')
    get '/jobs'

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

    ['/accounts/yaml', '/ledger', '/errors'].each do |path|
      _, log = capture_io { get path }

      assert_equal 200, last_response.status, path
      assert_match(/menú/, log)
      refute_includes menu, 'class="count"'
    end
  end

  def test_ledger_menu_marks_the_settings_page
    get '/ledger', {}, 'dineritos.user' => owner

    assert_includes menu, '<a href="/ledger" aria-current="page">Configuración</a>'
  end

  # The pages outside the ledger are a click away, on its settings page.
  def test_settings_lead_to_the_profile_a_new_ledger_and_the_users_for_an_admin
    get '/ledger', {}, 'dineritos.user' => owner
    { '/profile' => 'Mi cuenta', '/ledgers/new' => 'Nuevo ledger', '/admin' => 'Usuarios' }.each do |href, label|
      assert_includes last_response.body, %(<a href="#{href}">#{label}</a>)
    end

    get '/ledger', {}, 'dineritos.user' => owner.with(role: 'user')
    refute_includes last_response.body, 'href="/admin"'
  end

  def test_dashboard_is_recientes_with_its_peers_beside_it_and_the_upload
    get '/'

    nav = last_response.body[%r{<nav aria-label="Estados de cuenta">.*?</nav>}m]
    assert_equal ['<h1>Recientes</h1>', '<a href="/accounts">Cuentas</a>', '<a href="/jobs">Bitácora</a>'],
                 nav.scan(%r{<h1>.*?</h1>|<a href.*?</a>})
    # Never yellow: the PDFs come from the Shortcut of the phone.
    assert_includes last_response.body, '<a class="button" href="/upload">Subir estado de cuenta</a>'
  end

  def test_without_accounts_the_cta_is_the_first_account_in_ink_and_the_upload_page_hides_it
    File.delete(File.join(@dir, 'config', 'accounts.yaml'))

    get '/'

    assert_includes last_response.body, '<a class="button primary ink" href="/accounts/new">Dar de alta una cuenta</a>'
    refute_includes last_response.body, 'href="/upload"'

    get '/accounts/new'

    refute_includes last_response.body, 'Dar de alta una cuenta'
  end

  def test_jobs_page_is_bitacora_with_recientes_beside_it
    get '/jobs'

    assert_includes last_response.body, '<h1>Bitácora</h1>'
    assert_includes last_response.body, '<a href="/">Recientes</a>'
    assert_includes last_response.body, '<title>Bitácora</title>'
  end

  def test_accounts_list_is_cuentas_with_recientes_beside_it
    get '/accounts'

    assert_includes last_response.body, '<h1>Cuentas</h1>'
    assert_includes last_response.body, '<a href="/">Recientes</a>'
    assert_includes last_response.body, '<title>Cuentas</title>'
  end

  def test_other_pages_of_cuentas_show_the_title_row_as_links
    get '/accounts/new'

    assert_includes last_response.body, '<a href="/">Recientes</a>'
    assert_includes last_response.body, '<h1>Nueva cuenta</h1>'
  end

  # A page under one of the three keeps it marked: the page has its own h1, so the name stays a link.
  def test_pages_under_cuentas_and_bitacora_keep_their_name_current
    job = Dineritos::App.jobs.push(label: 'AMEX 2608') { nil }
    { '/accounts/new' => %w[/accounts Cuentas], "/jobs/#{job.id}" => %w[/jobs Bitácora] }.each do |path, (href, label)|
      get path

      assert_includes last_response.body, %(<a href="#{href}" aria-current="true">#{label}</a>), path
      assert_includes last_response.body, '<a href="/">Recientes</a>', path
    end
  end

  def test_inbox_is_bandeja_under_the_title_row
    get '/inbox'

    assert_includes last_response.body, '<a href="/">Recientes</a>'
    assert_includes last_response.body, '<h1>Bandeja</h1>'
    assert_includes last_response.body, '<title>Bandeja</title>'
  end

  def test_upload_page_has_the_title_row_without_the_upload_button
    get '/upload'

    assert_includes last_response.body, '<a href="/jobs">Bitácora</a>'
    refute_includes last_response.body, 'href="/upload"'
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
      # "‹ Cuentas" replaces the row of sections and the upload: an account page is one level down.
      assert_includes body, '<div class="account-nav"><a href="/accounts">‹ Cuentas</a>', path
      refute_includes body, 'Subir estado de cuenta', path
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
