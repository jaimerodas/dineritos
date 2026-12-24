# frozen_string_literal: true

require 'test_helper'
require 'rack/test'
require 'rack/builder'
require_relative '../../app/profile'
require_relative '../../app/ledgers'

# /profile and the delete of a ledger (/ledgers/<id>/delete), outside any ledger. The
# admin owns 'test', the adopted ledger, and 'Casa', a ledger of its own with no remote.
class ProfileTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  def app
    Rack::Builder.new do
      use Dineritos::ProfilePage
      use Dineritos::Ledgers
      run ->(_env) { [200, {}, ['abajo']] }
    end
  end

  def setup
    dir = enter_db_ledger
    Dineritos::Ledger.current = nil
    @owner = Dineritos::Users.find_by_email('admin@example.com')
    env 'dineritos.user', @owner
    @casa = Dineritos::Ledger.create(owner_id: @owner.id, name: 'Casa')
    Dineritos::NewLedger.prepare(@casa.repo_dir)
    @pdfs = Dineritos::LocalPdfs.new(File.join(dir, '..', 'bucket'))
    Dineritos::App.s3 = @pdfs
    Dineritos::App.jobs = Dineritos::Jobs.new(log_path: File.join(dir, '..', 'jobs.jsonl'))
    Dineritos::App.inbox = Dineritos::Inbox.new(File.join(dir, '..', 'incoming'))
  end

  def teardown
    leave_test_ledger
    Dineritos::App.s3 = nil
    Dineritos::App.jobs = nil
    Dineritos::App.inbox = nil
  end

  def test_the_page_lists_the_ledgers_and_offers_the_delete_of_its_own
    get '/profile'

    body = last_response.body
    assert_equal 200, last_response.status
    assert_includes body, '<a href="/profile" aria-current="page">Mi cuenta</a>'
    assert_includes body, '<a href="/">Ledgers</a>', 'the way back'
    assert_includes body, 'admin@example.com'
    assert_includes body, %(<a href="/l/#{@casa.id}/">Casa</a>)
    assert_includes body, %(href="/ledgers/#{@casa.id}/delete")
    refute_includes body, 'href="/ledgers/test/delete"', 'the adopted ledger shares its PDFs'
    assert_includes body, 'sin remoto'
    assert_includes body, 'href="/passkeys"'
  end

  def test_the_page_shows_the_month_against_the_cap_and_the_history
    add_usage(@owner, Time.now, 1_250_000, upload: 'a')
    add_usage(@owner, Time.now, 250_000, upload: 'a')

    get '/profile'

    assert_includes last_response.body, 'Este mes: 1.50 de 3.00 USD.'
    assert_equal %w[1 1 0 1.50], month_row.scan(%r{<td data-label="[^"]+">([^<]*)</td>}).flatten
  end

  # The failures come from the job log of each ledger. Beto has one ledger, so the shared
  # fake job log counts once.
  def test_the_history_counts_the_failed_jobs_of_the_month
    beto = user('beto@example.com')
    Dineritos::Ledger.create(owner_id: beto.id, name: 'Beto')
    Dineritos::App.jobs.push(label: 'AMEX 2610') { raise 'no' }
    Dineritos::App.jobs.work_one
    env 'dineritos.user', beto

    get '/profile'

    assert_equal %w[0 0 1 0.00], month_row.scan(%r{<td data-label="[^"]+">([^<]*)</td>}).flatten
  end

  def test_the_page_says_so_when_there_is_no_usage
    get '/profile'

    assert_includes last_response.body, 'Todavía no hay llamadas al modelo.'
  end

  # The heading is the person: the name, and the email under it. Without a name, the email.
  def test_the_heading_is_the_name_or_else_the_email
    get '/profile'

    assert_includes last_response.body, '<h1>admin@example.com</h1>'

    Dineritos::Users.rename(@owner.id, 'Ana')
    env 'dineritos.user', Dineritos::Users.find(@owner.id)
    get '/profile'

    assert_includes last_response.body, '<h1>Ana</h1>'
    assert_includes last_response.body, '<p class="meta">admin@example.com</p>'
  end

  # The forms wait behind Editar. An email error opens them again, next to its message.
  def test_the_forms_wait_behind_editar_and_an_email_error_opens_them
    get '/profile'

    assert_includes last_response.body, '<details class="profile-edit">'

    get '/profile?error=email'

    assert_includes last_response.body, '<details class="profile-edit" open>'
  end

  def test_rename_saves_the_name_and_empty_is_none
    post '/profile/name', name: '  Ana  '

    assert_equal [303, '/profile'], [last_response.status, URI(last_response.location).path]
    assert_equal 'Ana', Dineritos::Users.find(@owner.id).name

    post '/profile/name', name: ' '

    assert_nil Dineritos::Users.find(@owner.id).name
  end

  def test_change_email_mails_the_link_and_keeps_the_email_until_the_click
    with_mailer do |mailer|
      post '/profile/email', email: ' nuevo@example.com '

      assert_equal ['/profile', 'notice=email'], [URI(last_response.location).path, URI(last_response.location).query]
      assert_equal(['nuevo@example.com'], mailer.sent.map { it[:to] })
      assert_equal 'admin@example.com', Dineritos::Users.find(@owner.id).email
    end
  end

  # A second submit within the minute (a double tap, a password manager) is over the limit:
  # it sends nothing and says the same as the first, which did send.
  def test_a_second_submit_within_the_minute_sends_nothing_and_says_the_same
    with_mailer do |mailer|
      2.times do
        post '/profile/email', email: 'nuevo@example.com'

        assert_equal 'notice=email', URI(last_response.location).query
      end
      assert_equal 1, mailer.sent.size
    end
  end

  def test_change_email_refuses_a_bad_or_the_same_email
    with_mailer do |mailer|
      { 'nuevo' => 'error=email', 'ADMIN@example.com' => 'error=same' }.each do |email, query|
        post '/profile/email', email: email

        assert_equal query, URI(last_response.location).query, email
      end
      assert_empty mailer.sent
    end
  end

  def test_a_mail_failure_on_change_email_says_so
    failing = Object.new
    def failing.deliver(**) = raise(Dineritos::Postmark::Error, 'Postmark: inactive recipient')
    Dineritos::Log.sink = StringIO.new
    with_mailer(failing) do
      post '/profile/email', email: 'nuevo@example.com'

      assert_equal 'error=mail', URI(last_response.location).query
    end
  ensure
    Dineritos::Log.sink = nil
  end

  def test_the_delete_page_says_what_goes_and_links_the_export
    get "/ledgers/#{@casa.id}/delete"

    body = last_response.body
    assert_equal 200, last_response.status
    assert_includes body, 'esta es su única copia'
    assert_includes body, %(href="/l/#{@casa.id}/ledger/export")
    assert_includes body, '<form method="post">'
  end

  def test_the_delete_page_names_the_remote_that_stays
    Dineritos::LedgerRepo.for(@casa).git('remote', 'add', 'origin', 'git@github.com:ana/casa.git')

    get "/ledgers/#{@casa.id}/delete"

    assert_includes last_response.body, '<code>git@github.com:ana/casa.git</code> se queda como está'
  end

  def test_delete_with_the_name_deletes_the_ledger_and_its_pdfs
    put_pdf(@casa)

    post "/ledgers/#{@casa.id}/delete", confirm: ' Casa '

    assert_equal [303, '/profile', 'notice=ledger_deleted'],
                 [last_response.status, URI(last_response.location).path, URI(last_response.location).query]
    assert_nil Dineritos::Ledger.find(@casa.id)
    refute_path_exists @casa.dir
    assert_empty @pdfs.list("#{@casa.pdf_prefix}/accounts/AMEX/")
  end

  def test_delete_without_the_name_deletes_nothing
    post "/ledgers/#{@casa.id}/delete", confirm: 'casa'

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'escribe el nombre del ledger: Casa'
    assert Dineritos::Ledger.find(@casa.id)
  end

  # A job writes to the bucket and the ledger after its model call.
  def test_delete_waits_for_a_job_in_progress
    Dineritos::App.jobs.push(label: 'AMEX 2610') { nil }

    post "/ledgers/#{@casa.id}/delete", confirm: 'Casa'

    assert_equal 409, last_response.status
    assert_includes last_response.body, 'en curso'
    assert_path_exists @casa.repo_dir
  end

  def test_delete_waits_for_a_classification_in_progress
    pdf = File.join(@casa.dir, 'x.pdf')
    File.write(pdf, 'pdf')
    Dineritos::App.inbox.add(pdf, 'x.pdf')

    post "/ledgers/#{@casa.id}/delete", confirm: 'Casa'

    assert_equal 409, last_response.status
  end

  # The row stays, so a second click finishes the delete.
  def test_a_bucket_failure_says_so_and_keeps_the_ledger
    failing = Object.new
    def failing.delete_prefix(_) = raise(Dineritos::S3::Error, 'S3 DELETE failed (503)')
    Dineritos::App.s3 = failing

    post "/ledgers/#{@casa.id}/delete", confirm: 'Casa'

    assert_equal 502, last_response.status
    assert_includes last_response.body, 'Prueba otra vez'
    assert Dineritos::Ledger.find(@casa.id)
  end

  # The same answer as an unknown id, for the ledger of another user (the admin aside) and,
  # for everyone, the adopted ledger.
  def test_another_users_ledger_and_the_adopted_ledger_are_the_404_of_an_unknown_id
    foreign = Dineritos::Ledger.create(owner_id: user('b@example.com').id, name: 'Ajeno')
    get '/ledgers/nope0000/delete'
    unknown = [last_response.status, last_response.body]

    [[user('c@example.com'), foreign.id, 'Ajeno'], [@owner, 'test', 'Prueba']].each do |actor, id, name|
      env 'dineritos.user', actor
      %i[get post].each do |method|
        send(method, "/ledgers/#{id}/delete", confirm: name)

        assert_equal unknown, [last_response.status, last_response.body], "#{method} #{id}"
      end
    end
    assert_equal 404, unknown.first
    assert Dineritos::Ledger.find(foreign.id)
    assert Dineritos::Ledger.find('test')
  end

  # The admin deletes the ledger of another user from that user's page, and goes back there.
  def test_the_admin_deletes_the_ledger_of_another_user
    beto = user('b@example.com')
    foreign = Dineritos::Ledger.create(owner_id: beto.id, name: 'Ajeno')
    Dineritos::NewLedger.prepare(foreign.repo_dir)

    get "/ledgers/#{foreign.id}/delete"

    assert_includes last_response.body, 'esta es su única copia'
    refute_includes last_response.body, 'ledger/export', 'the admin cannot open the ledger of another user'
    assert_includes last_response.body, %(href="/admin/users/#{beto.id}">Cancelar)

    post "/ledgers/#{foreign.id}/delete", confirm: 'Ajeno'

    assert_equal "/admin/users/#{beto.id}", URI(last_response.location).path
    assert_nil Dineritos::Ledger.find(foreign.id)
  end

  private

  # Signin's mailer and APP_URL for its links, put back after the block.
  def with_mailer(mailer = Struct.new(:sent) { def deliver(**message) = sent << message }.new([]))
    Dineritos::Signin.mailer = mailer
    with_env('APP_URL' => 'https://dineritos.test') { yield mailer }
  ensure
    Dineritos::Signin.mailer = nil
  end

  # The row of this month in the history.
  def month_row
    month = "#{Dineritos::Period::MONTHS[Date.today.month - 1].capitalize} #{Date.today.year}"
    last_response.body[%r{<th scope="row">#{month}</th>.*?</tr>}m] || flunk('no row for this month')
  end

  def user(email)
    Dineritos::DB.insert("INSERT INTO users (email, status, created_at) VALUES (?, 'active', ?)", email,
                         Time.now.utc.iso8601)
    Dineritos::Users.find_by_email(email)
  end

  def add_usage(person, at, micros, upload:)
    Dineritos::DB.execute('INSERT INTO usage (user_id, ledger_id, upload, prompt, model, input_tokens, ' \
                          "output_tokens, cost_micros, at) VALUES (?, ?, ?, 'default', 'm', 1, 1, ?, ?)",
                          person.id, @casa.id, upload, micros, at.utc.iso8601)
  end

  def put_pdf(ledger)
    pdf = File.join(ledger.dir, 'in.pdf')
    File.write(pdf, 'pdf')
    @pdfs.put("#{ledger.pdf_prefix}/accounts/AMEX/AMEX 2608.pdf", pdf)
  end
end
