# frozen_string_literal: true

require 'test_helper'
require 'rack/test'
require 'rack/builder'
require 'fileutils'
require 'stringio'
# Two tests use these before any test parses config.ru, which requires them too.
require_relative '../../app/login'
require_relative '../../app/ledger_scope'

class AppTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  CONFIG_RU = File.expand_path('../../config.ru', __dir__)
  ENV_VARS = { 'SESSION_SECRET' => 's' * 64, 'APP_URL' => 'https://dineritos.test' }.freeze

  # Keeps each message instead of sending it.
  class FakeMailer
    attr_reader :sent

    def initialize
      @sent = []
    end

    def deliver(**message) = @sent << message
  end

  class FailingMailer
    def deliver(**) = raise(Dineritos::Postmark::Error, 'Postmark: inactive recipient')
  end

  def setup
    @previous_env = ENV.to_h.slice(*ENV_VARS.keys)
    ENV.merge!(ENV_VARS)
    @mailer = FakeMailer.new
    Dineritos::Signin.mailer = @mailer
    # A ledger in the database, as config.ru expects, but not current on this thread:
    # each request gets it from LedgerScope. Its owner is the admin, admin@example.com.
    @dir = enter_db_ledger
    Dineritos::Ledger.current = nil

    # config.ru calls App.jobs at load time; set it first so it keeps this instance
    # (no start, so no worker thread spins up under the tests).
    Dineritos::App.jobs = Dineritos::Jobs.new(log_path: File.join(@dir, 'jobs.jsonl'))
    Dineritos::App.inbox = Dineritos::Inbox.new(File.join(@dir, 'incoming'))
    Dineritos::App.inbox_worker = Dineritos::Inbox::Worker.new(Dineritos::App.inbox) { {} }
  end

  def teardown
    ENV_VARS.each_key { |key| ENV.delete(key) }
    ENV.merge!(@previous_env)
    Dineritos::Signin.mailer = nil
    leave_test_ledger
    Dineritos::App.jobs = nil
    Dineritos::App.inbox = nil
    Dineritos::App.inbox_worker = nil
  end

  def app
    @app ||= build_app(CONFIG_RU)
  end

  def admin = Dineritos::Users.find_by_email('admin@example.com')

  def link_token = Dineritos::Signin.issue(admin, ttl: 60)

  def sign_in = post("/login/#{link_token}")

  def test_up_without_session_is_ok
    get '/up'

    assert_equal 200, last_response.status
    assert_equal 'ok', last_response.body
  end

  def test_root_without_session_redirects_to_login
    get '/'

    assert_equal 302, last_response.status
    assert last_response.location.end_with?('/login')
  end

  def test_login_page_has_one_email_field
    get '/login'

    assert_equal 200, last_response.status
    assert_includes last_response.body, 'name="email"'
    refute_includes last_response.body, 'name="password"'
    assert_includes last_response.body, '<h1 class="wordmark">Dineritos</h1>'
    refute_includes last_response.body, 'class="tagline"'
  end

  # Login sits outside LedgerScope, so its pages run with no current ledger and read none.
  def test_login_pages_answer_with_no_current_ledger
    scope = ->(_env) { flunk 'a login page reached LedgerScope' }
    Dineritos::LedgerScope.stub(:new, ->(_app) { scope }) { app } # config.ru builds the stack once

    get '/login'
    assert_equal 200, last_response.status
    post '/login', email: 'admin@example.com'
    assert_equal 200, last_response.status
    get "/login/#{link_token}"
    assert_equal 200, last_response.status
    post '/login/nope'
    assert_equal 200, last_response.status
  end

  # LedgerScope lends the ledger to one request. Puma reuses its threads, so the next
  # request on this thread must not find the last one's ledger.
  def test_a_request_has_the_ledger_and_leaves_none_on_its_thread
    Dineritos::Ledger.update('test', name: 'Casa')
    sign_in

    get '/l/test/'

    assert_includes last_response.body, 'Casa', 'the page read the ledger'
    assert_raises(Dineritos::NoLedger) { Dineritos::Ledger.current }
  end

  def test_style_without_session_is_ok
    get '/style.css'

    assert_equal 200, last_response.status
  end

  def test_the_icons_of_the_login_page_need_no_session
    get '/login'
    icons = last_response.body.scan(/<link rel="(?:icon|apple-touch-icon)" href="([^"]+)"/).flatten
    assert_equal %w[/favicon.ico /icon.svg /apple-touch-icon.png], icons

    types = icons.map do |path|
      get path
      assert_equal 200, last_response.status, path
      last_response.media_type
    end
    assert_equal %w[image/vnd.microsoft.icon image/svg+xml image/png], types
  end

  # Login serves the static files, so its setting is the one that counts. Without it,
  # a browser keeps an old style.css after a deploy.
  def test_static_files_are_revalidated_on_each_request
    get '/style.css'

    assert_includes last_response.headers['cache-control'].to_s, 'no-cache'
  end

  def test_asking_for_a_link_mails_it
    post '/login', email: 'admin@example.com'

    assert_equal(['admin@example.com'], @mailer.sent.map { |message| message[:to] })
    assert_includes @mailer.sent.first[:text], 'https://dineritos.test/login/'
  end

  # After the send, the form gives way to what happens next, so nothing asks for a second link.
  # The address shows, so a typo shows too. A stranger learns why no email comes.
  def test_asking_for_a_link_says_to_check_that_address
    post '/login', email: ' admin@example.com '

    body = last_response.body
    assert_includes body, '<h2>Revisa tu correo</h2>'
    assert_includes body, 'Si <strong>admin@example.com</strong> tiene una cuenta, te llega un enlace para entrar.'
    assert_includes body, 'Dineritos es por invitación'
    assert_includes body, '<a href="/login">Usar otro correo</a>'
    refute_includes body, 'name="email"'
  end

  def test_the_address_on_the_page_is_escaped
    post '/login', email: '<script>x</script>@example.com'

    refute_includes last_response.body, '<script>x</script>'
    assert_includes last_response.body, '&lt;script&gt;x&lt;/script&gt;@example.com'
  end

  # The page must not tell which addresses have an account: apart from the address, it is the same.
  def test_asking_for_a_link_answers_the_same_page_for_every_email
    post '/login', email: 'admin@example.com'
    known = last_response.body.sub('admin@example.com', 'X')
    post '/login', email: 'nadie@example.com'

    assert_equal 200, last_response.status
    assert_equal known, last_response.body.sub('nadie@example.com', 'X')
  end

  # bin/signin-link is the way in when mail fails; the page stays the same.
  def test_a_mail_failure_is_logged_and_shows_the_same_page
    post '/login', email: 'nadie@example.com'
    expected = last_response.body.sub('nadie@example.com', 'X')
    Dineritos::Signin.mailer = FailingMailer.new
    log = StringIO.new
    Dineritos::Log.sink = log

    post '/login', email: 'admin@example.com'

    assert_equal 200, last_response.status
    assert_equal expected, last_response.body.sub('admin@example.com', 'X')
    assert_includes log.string, 'inactive recipient'
  ensure
    Dineritos::Log.sink = nil
  end

  # Mail scanners open the links in an email: the GET must leave the token unused.
  def test_a_link_page_has_one_button_and_keeps_the_token
    token = link_token

    get "/login/#{token}"

    assert_equal 200, last_response.status
    assert_includes last_response.body, '<button type="submit" class="primary"'
    refute_includes last_response.body, 'name="email"'
    assert_equal 'strict-origin', last_response.headers['referrer-policy'], 'the token never leaves in a Referer'

    post "/login/#{token}"

    assert_equal 302, last_response.status
  end

  def test_a_link_signs_in
    sign_in

    assert_equal 302, last_response.status
    assert_equal '/', URI(last_response.location).path

    get '/'

    assert_equal '/l/test/', URI(last_response.location).path

    follow_redirect!

    assert_equal 200, last_response.status
  end

  def test_a_used_link_shows_the_expired_page
    token = link_token
    post "/login/#{token}"
    post '/logout'

    post "/login/#{token}"

    assert_includes last_response.body, 'Este enlace ya se usó o venció'

    get '/'

    assert_equal '/login', URI(last_response.location).path
  end

  # People go back to an app through the email of its invitation.
  def test_a_used_link_opens_the_app_for_a_person_with_a_session
    token = link_token
    post "/login/#{token}"

    get "/login/#{token}"
    assert_equal '/', URI(last_response.location).path
    post "/login/#{token}"
    assert_equal '/', URI(last_response.location).path
    get '/'
    assert_equal '/l/test/', URI(last_response.location).path
  end

  def test_an_expired_link_says_so_before_the_button
    get '/login/nope'

    assert_includes last_response.body, 'Este enlace ya se usó o venció'
    assert_includes last_response.body, 'name="email"'
  end

  def test_an_invited_person_is_greeted_and_starts_at_the_upload_of_a_ledger_of_their_own
    Dineritos::Users.rename(admin.id, 'Pablo')
    guest = Dineritos::Users.invite(email: 'eva@example.com', name: 'Eva <3')
    Dineritos::Signin.invite(guest)
    path = @mailer.sent.last[:text][%r{/login/\S+}]

    get path
    assert_includes last_response.body, '<h2>Hola, Eva &lt;3</h2>'
    assert_includes last_response.body, 'Pablo te invitó a Dineritos.'
    assert_empty Dineritos::Ledger.owned_by(guest.id)

    post path
    ledger = Dineritos::Ledger.owned_by(guest.id).first
    assert_equal 'Mis finanzas', ledger.name
    assert_equal "/l/#{ledger.id}/upload", URI(last_response.location).path
    follow_redirect!
    assert_equal 200, last_response.status
    assert_includes last_response.body, '<h1>Hola, Eva &lt;3. Vamos a ver en qué se va tu dinero.</h1>'
    assert_includes last_response.body, 'lo manda a OpenAI.'
    assert_includes last_response.body, '<a href="/ledgers/new#repo">Conecta tu repo</a>'

    post "/login/#{Dineritos::Signin.issue(guest, ttl: 60)}"
    assert_equal '/', URI(last_response.location).path
    assert_equal 1, Dineritos::Ledger.owned_by(guest.id).size
  end

  def test_a_link_that_changes_the_email_signs_in_with_the_new_one
    token = Dineritos::Signin.issue(admin, ttl: 60, new_email: 'nuevo@example.com')

    post "/login/#{token}"

    assert_equal '/', URI(last_response.location).path
    assert_equal 1, Dineritos::Users.find_by_email('nuevo@example.com').id
  end

  # Another user took the email between the request and the click.
  def test_a_link_to_an_email_of_another_user_says_so_and_signs_in_nobody
    token = Dineritos::Signin.issue(admin, ttl: 60, new_email: 'beto@example.com')
    Dineritos::Users.invite(email: 'beto@example.com')

    post "/login/#{token}"

    assert_includes last_response.body, 'Ese correo ya es de otra cuenta'
    assert Dineritos::Users.find_by_email('admin@example.com')
    get '/'
    assert_equal '/login', URI(last_response.location).path
  end

  def test_an_unknown_link_shows_the_expired_page
    post '/login/nope'

    assert_includes last_response.body, 'Este enlace ya se usó o venció'
    assert_includes last_response.body, 'name="email"', 'the page offers a new link'
  end

  def test_sign_in_sets_cookie_flags
    sign_in

    cookie = last_response.headers['set-cookie'].to_s.downcase
    assert_includes cookie, 'httponly'
    assert_includes cookie, 'samesite=lax'
    assert_includes cookie, 'expires'
  end

  def test_logout_ends_session
    sign_in
    post '/logout'

    assert_equal 302, last_response.status
    assert_equal '/login', URI(last_response.location).path

    get '/'

    assert_equal '/login', URI(last_response.location).path
  end

  # The session is cleared too, so an unblock does not bring it back.
  def test_a_blocked_user_loses_the_session
    sign_in
    Dineritos::DB.execute("UPDATE users SET status = 'blocked' WHERE id = ?", admin.id)

    get '/'

    assert_equal 302, last_response.status
    assert last_response.location.end_with?('/login')

    Dineritos::DB.execute("UPDATE users SET status = 'active' WHERE id = ?", admin.id)
    get '/'

    assert_equal '/login', URI(last_response.location).path
  end

  # "Salir de todos lados" adds 1 to session_version.
  def test_a_new_session_version_signs_out
    sign_in
    Dineritos::DB.execute('UPDATE users SET session_version = 2 WHERE id = ?', admin.id)

    get '/'

    assert_equal 302, last_response.status
    assert last_response.location.end_with?('/login')
  end

  def test_the_app_gets_the_signed_in_user
    @app = Rack::Builder.new do
      use Dineritos::Login
      run ->(env) { [200, {}, [env['dineritos.user'].email]] }
    end.to_app

    sign_in
    get '/'

    assert_equal 'admin@example.com', last_response.body
  end

  # The iOS Shortcut has no cookie: a bearer token of api_tokens opens /api/, and only /api/.
  def test_api_with_a_token_reaches_the_app
    File.write(File.join(@dir, 'config', 'accounts.yaml'), "AMEX:\n  beancount_account: \"Liabilities:Amex\"\n")
    pdf = Rack::Test::UploadedFile.new(StringIO.new('%PDF'), 'application/pdf', original_filename: 'AMEX 2608.pdf')

    header 'Authorization', "Bearer #{Dineritos::ApiTokens.create('test', 'iPhone')}"
    post '/api/upload', pdf: pdf

    assert_equal 202, last_response.status
    assert_equal ['AMEX 2608.pdf'], Dineritos::App.inbox.items.map(&:filename)
  end

  # The token names the ledger: an upload goes to the ledger of its token.
  def test_api_runs_in_the_ledger_of_the_token
    other = Dineritos::Ledger.create(owner_id: admin.id, name: 'Otro')
    seen = []
    app_call = lambda do |env|
      seen << [env['PATH_INFO'], Dineritos::Ledger.current.id]
      [202, {}, []]
    end
    app # config.ru builds the stack once, before the stub

    header 'Authorization', "Bearer #{Dineritos::ApiTokens.create(other.id, 'iPad')}"
    Dineritos::App.stub(:call, app_call) { post '/api/upload' }

    assert_equal [['/api/upload', other.id]], seen
  end

  def test_api_without_a_token_is_a_json_401_not_a_redirect
    Dineritos::ApiTokens.create('test', 'iPhone')

    post '/api/upload'

    assert_api_unauthorized
  end

  def test_api_with_an_unknown_token_is_unauthorized
    Dineritos::ApiTokens.create('test', 'iPhone')

    header 'Authorization', 'Bearer nope'
    post '/api/upload'

    assert_api_unauthorized
  end

  def test_api_with_a_revoked_token_is_unauthorized
    raw = Dineritos::ApiTokens.create('test', 'iPhone')
    Dineritos::ApiTokens.revoke('test', Dineritos::ApiTokens.for_ledger('test').first['token_sha256'])

    header 'Authorization', "Bearer #{raw}"
    post '/api/upload'

    assert_api_unauthorized
  end

  # A token opens the routes of its scope only: one that uploads reads nothing, and one
  # that reads uploads nothing.
  def test_a_token_opens_only_the_api_of_its_scope
    header 'Authorization', "Bearer #{Dineritos::ApiTokens.create('test', 'iPhone', 'upload')}"
    mcp 'ping'

    assert_api_unauthorized

    header 'Authorization', "Bearer #{Dineritos::ApiTokens.create('test', 'Claude', 'read')}"
    post '/api/upload'

    assert_api_unauthorized
  end

  # Sinatra unescapes a path before it picks a route, so the scope is checked at the route.
  def test_an_escaped_path_does_not_get_past_the_scope
    header 'Authorization', "Bearer #{Dineritos::ApiTokens.create('test', 'iPhone', 'upload')}"
    mcp 'ping', path: '/api/%6dcp'

    assert_api_unauthorized
  end

  # Claude calls from Anthropic's servers, with no cookie. A foreign Origin must not stop it.
  def test_mcp_answers_a_token_that_reads_in_its_ledger
    other = Dineritos::Ledger.create(owner_id: admin.id, name: 'Otro')
    header 'Authorization', "Bearer #{Dineritos::ApiTokens.create(other.id, 'Claude', 'read')}"
    header 'Origin', 'https://claude.ai'

    mcp 'tools/call', name: 'contexto'

    assert_equal 200, last_response.status
    # The ledger has no clone yet, so the tool fails, but in the ledger of the token.
    assert_includes JSON.parse(last_response.body).dig('result', 'content', 0, 'text'), other.id
  end

  def test_mcp_without_a_token_is_unauthorized
    mcp 'ping'

    assert_api_unauthorized
  end

  # Before api_tokens, API_TOKEN opened /api/. Migration reads it once; Login never does.
  def test_api_token_in_env_opens_nothing
    with_env('API_TOKEN' => 'tok') do
      header 'Authorization', 'Bearer tok'
      post '/api/upload'
    end

    assert_api_unauthorized
  end

  def test_the_token_opens_nothing_outside_api
    header 'Authorization', "Bearer #{Dineritos::ApiTokens.create('test', 'iPhone')}"
    get '/'

    assert_equal 302, last_response.status
    assert last_response.location.end_with?('/login')
  end

  def test_loading_without_session_secret_raises
    ENV.delete('SESSION_SECRET')

    error = assert_raises(KeyError) { build_app(CONFIG_RU) }
    assert_includes error.message, '64'
  end

  private

  def mcp(method, path: '/api/mcp', **params)
    body = JSON.generate(jsonrpc: '2.0', id: 1, method: method, params: params)
    post path, body, 'CONTENT_TYPE' => 'application/json'
  end

  def assert_api_unauthorized
    assert_equal 401, last_response.status
    assert_equal({ 'error' => 'Token inválido' }, JSON.parse(last_response.body))
  end

  # Rack::Builder.parse_file returns just the app on Rack 3, but historically
  # returned [app, options] — handle both.
  def build_app(path)
    result = Rack::Builder.parse_file(path)
    result.is_a?(Array) ? result.first : result
  end
end
