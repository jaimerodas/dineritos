# frozen_string_literal: true

require 'test_helper'
require 'rack/test'
require 'stringio'

# From the first PDF of a new ledger to its account, its statement and its categories.
class FoundAccountPageTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  # Classifies "<issuer> <kind> <digits> <MM>.pdf" and reads one movement in each statement.
  class Model
    def extract(pdf, spec)
      issuer, kind, digits, month = File.basename(pdf, '.pdf').split
      return { 'transactions' => [], 'opening_balance' => 0, 'closing_balance' => 0 } unless classify?(spec)

      { 'account' => 'unknown', 'issuer' => issuer, 'kind' => kind, 'last_digits' => digits,
        'period_start' => "2026-#{month}-01", 'period_end' => Date.new(2026, month.to_i, -1).iso8601 }
    end

    def classify?(spec) = spec['format']['name'] == 'statement_classification'
    def ask(*) = { 'rows' => [] }
  end

  # A clone with no remote.
  class Repo
    def pull = nil
    def commit_and_push(_message) = nil
    def head = nil
    def origin = nil
  end

  def app = Dineritos::App

  def setup
    @dir = enter_test_ledger
    FileUtils.cp_r(File.join(Dineritos::NewLedger::TEMPLATE, '.'), @dir)
    app.repo = Repo.new
    app.client = Model.new
    app.s3 = Struct.new(:x) { def put(*) = nil }.new
    app.jobs = Dineritos::Jobs.new(log_path: File.join(@dir, 'jobs.jsonl'))
    app.inbox = Dineritos::Inbox.new(File.join(@dir, 'incoming'))
    app.inbox_worker = Dineritos::Inbox::Worker.new(app.inbox) { |pdf| app.classify(pdf) }
    Dineritos::Log.sink = StringIO.new
  end

  def teardown
    %i[repo client s3 jobs inbox inbox_worker].each { |name| app.public_send("#{name}=", nil) }
    leave_test_ledger
    Dineritos::Log.sink = $stdout
  end

  def upload(*names)
    files = names.map do |name|
      path = File.join(Dir.mktmpdir, "#{name}.pdf")
      File.write(path, "%PDF #{name}")
      Rack::Test::UploadedFile.new(path, 'application/pdf')
    end
    post '/upload', pdf: files
  end

  def read_all = app.inbox.items.reject(&:answer).each { app.inbox_worker.work_one }
  def path = URI(last_response.location).path
  def labels = app.jobs.all.map(&:label).sort
  def token(name) = app.inbox.items.find { |item| item.filename == "#{name}.pdf" }.token

  # The form as the page shows it, with the changes of the person.
  def confirm(token, **changes)
    get "/inbox/#{token}/account"
    form = last_response.body[%r{<form.*</form>}m]
    fields = form.scan(/<input[^>]* name="(\w+)" value="([^"]*)"/).to_h
    fields['kind'] = form[/<option value="(\w+)" selected/, 1]
    post "/inbox/#{token}/account", fields.merge(changes.transform_keys(&:to_s))
  end

  def test_the_first_pdf_leads_to_its_account_its_statement_and_the_categories
    get '/upload'
    assert_equal 200, last_response.status
    upload 'BBVA debit 4321 11'
    page = path
    get page
    assert_includes last_response.body, 'Leyendo tu PDF'
    assert_includes last_response.body, '<meta name="poll"'

    read_all
    get page, {}, 'SCRIPT_NAME' => LEDGER_ROOT
    assert_ledger_links(last_response.body)
    ['Esto encontramos', 'Cuenta de débito', '4321', '1 nov al 30 nov 2026', 'value="BBVA débito"'].each do |text|
      assert_includes last_response.body, text
    end
    refute_includes last_response.body, '<meta name="poll"'

    confirm page.split('/')[2]
    assert_equal '/categories', path
    assert_equal ['BBVA débito 2611'], labels
    app.jobs.work_one
    assert_equal ['ok'], app.jobs.all.map(&:status)
    assert_equal({ 'cutoff_day' => 31, 'beancount_account' => 'Assets:BBVA-débito' },
                 Dineritos::Config.accounts['BBVA débito'].slice('cutoff_day', 'beancount_account'))
    assert_empty Dineritos::Reports.check
    get page
    assert_equal '/inbox', path, 'the upload is not waiting any more'
  end

  def test_one_confirmation_answers_for_the_other_pdfs_of_the_account
    upload 'BBVA debit 4321 11', 'BBVA debit 4321 10', 'BBVA credit_card 1111 11', 'BBVA credit_card 2222 11'
    read_all
    confirm token('BBVA debit 4321 11')

    assert_equal ['BBVA débito 2610', 'BBVA débito 2611'], labels
    assert_match %r{\A/inbox/\h+/account\z}, path, 'the next account'
    get '/inbox'
    assert_includes last_response.body, 'Tarjeta de crédito, BBVA, termina en 1111'
    assert_includes last_response.body, '>Confirmar</a>'

    confirm token('BBVA credit_card 1111 11')
    confirm token('BBVA credit_card 2222 11')
    assert_equal '/categories', path
    assert_equal ['BBVA débito', 'BBVA tarjeta', 'BBVA tarjeta-2222'], Dineritos::Config.accounts.keys
  end

  def test_the_person_corrects_what_the_pdf_is
    upload 'BBVA debit 4321 11', 'Nu other 1 11'
    read_all
    confirm token('BBVA debit 4321 11'), kind: 'credit_card', issuer: 'Banco Zeus'
    assert_equal 'Liabilities:Banco-Zeus-tarjeta', Dineritos::Config.accounts['Banco Zeus tarjeta']['beancount_account']

    get "/inbox/#{token('Nu other 1 11')}/account"
    assert_includes last_response.body, '¿De qué cuenta es?'
    confirm token('Nu other 1 11'), kind: ''
    assert_equal 422, last_response.status
    assert_includes last_response.body, 'Falta el banco o el tipo de cuenta'
    confirm token('Nu other 1 11'), existing: 'Banco Zeus tarjeta', period: '2610'
    assert_includes labels, 'Banco Zeus tarjeta 2610'
    assert_equal 1, Dineritos::Config.accounts.size
  end

  # Both names make Assets:BBVA-débito, and the movements of the two would mix.
  def test_two_names_never_share_a_beancount_account
    upload 'BBVA debit 4321 11', 'BBVA debit 9999 11'
    read_all
    confirm token('BBVA debit 4321 11'), name: ''
    confirm token('BBVA debit 9999 11'), name: 'BBVA-débito'

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'Ya hay una cuenta con ese nombre'
    assert_equal ['BBVA débito'], Dineritos::Config.accounts.keys
  end

  def test_a_refusal_opens_no_account
    upload 'BBVA debit 4321 11'
    read_all
    one = token('BBVA debit 4321 11')
    [{ name: 'a/b' }, { period: '2613' }, { existing: 'Otra' }, { kind: 'x' }].each do |changes|
      confirm one, **changes
      assert_equal 422, last_response.status, changes
    end
    app.client = nil
    confirm one
    assert_equal 422, last_response.status
    assert_empty Dineritos::Config.accounts
    assert_empty labels
  end

  # The corrida is still in the queue, so the account has no directory. It makes its own guesses.
  def test_the_categories_can_come_before_the_first_statement
    upload 'BBVA debit 4321 11'
    read_all
    confirm token('BBVA debit 4321 11')
    post '/categories', category: { 'Expenses' => { '0' => { 'name' => 'Súper', 'on' => '1' } } }

    assert_equal '/inbox', path
    assert_equal ['BBVA débito 2611'], labels
  end

  # The corrida ends while the person still chooses: there was nothing to guess from.
  def test_the_categories_ask_for_the_guesses_that_the_statement_did_not_get
    upload 'BBVA debit 4321 11'
    read_all
    confirm token('BBVA debit 4321 11')
    app.jobs.work_one
    post '/categories', category: { 'Expenses' => { '0' => { 'name' => 'Súper', 'on' => '1' } } }

    assert_equal '/inbox', path
    assert_includes labels, 'Sugerencias BBVA débito 2611'
  end
end
