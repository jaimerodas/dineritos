# frozen_string_literal: true

require 'test_helper'
require 'rack/test'
require 'fileutils'
require 'stringio'

class UploadsTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  # A page that follows a corrida: poll.js fetches it again until the fresh page has no marker.
  POLLS = '<meta name="poll" content="3"><script src="/poll.js" defer></script>'

  class FakeClient
    attr_reader :extractions
    attr_accessor :classification, :classify_error, :extract_error, :guess_error

    # Revisar's guesses, after a good job: the first row goes to Expenses:Food.
    def ask(_text, _spec)
      raise @guess_error if @guess_error

      { 'rows' => [{ 'row' => 1, 'accounts' => %w[Expenses:Food] }] }
    end

    def initialize
      @extractions = []
      @classification = { 'account' => 'unknown', 'period_start' => nil, 'period_end' => nil }
    end

    def extract(_path, spec)
      name = spec['format']['name']
      @extractions << name
      raise @classify_error if @classify_error && name == 'statement_classification'
      return @classification if name == 'statement_classification'
      raise @extract_error if @extract_error

      { 'transactions' => [{ 'date' => '2025-08-03', 'description' => 'X', 'amount' => -10.0, 'currency' => 'MXN' }] }
    end
  end

  # The bucket and the clone. Both append to one shared `order` array, which is what
  # lets a test assert that the PDF reached S3 between the pull and the push.
  class FakeS3
    attr_reader :calls
    attr_accessor :put_error

    def initialize(order = [])
      @order = order
      @calls = []
    end

    def presigned_url(key, **)
      @calls << key
      "https://s3.example/#{key.gsub(' ', '%20')}?sig=1"
    end

    def put(key, _path)
      raise Dineritos::S3::Error.new(@put_error, status: 500) if @put_error

      @order << :put
      @calls << key
    end
  end

  class FakeRepo
    attr_reader :messages
    attr_accessor :pull_error

    def initialize(order = [])
      @order = order
      @messages = []
    end

    def pull
      @order << :pull
      raise Dineritos::LedgerRepo::Error, @pull_error if @pull_error
    end

    # The real LedgerRepo answers whether it pushed anything; the job ignores it.
    def commit_and_push(message)
      @order << :commit_and_push
      @messages << message
    end
  end

  def setup
    @dir = enter_db_ledger
    File.write(File.join(@dir, 'config', 'accounts.yaml'), <<~YAML)
      AMEX:
        beancount_account: "Liabilities:Amex"
      BBVA:
        beancount_account: "Assets:BBVA"
        cutoff_day: 31
      CETES:
        beancount_account: "Assets:CETES"
        converter_type: cetes_directo
    YAML
    File.write(File.join(@dir, 'main.beancount'), '')

    Dineritos::App.jobs = Dineritos::Jobs.new(log_path: File.join(@dir, 'jobs.jsonl'))
    @incoming = File.join(@dir, 'incoming')
    Dineritos::App.inbox = Dineritos::Inbox.new(@incoming)
    @worker = Dineritos::Inbox::Worker.new(Dineritos::App.inbox) { |pdf| Dineritos::App.classify(pdf) }
    Dineritos::App.inbox_worker = @worker
    @client = FakeClient.new
    @order = []
    @s3 = FakeS3.new(@order)
    @repo = FakeRepo.new(@order)
    Dineritos::App.client = @client
    Dineritos::App.s3 = @s3
    Dineritos::App.repo = @repo
    Dineritos::Log.sink = StringIO.new
  end

  def teardown
    leave_test_ledger
    Dineritos::App.jobs = nil
    Dineritos::App.inbox = nil
    Dineritos::App.inbox_worker = nil
    Dineritos::App.client = nil
    Dineritos::App.s3 = nil
    Dineritos::App.repo = nil
    Dineritos::Log.sink = $stdout
  end

  def app
    Dineritos::App
  end

  def test_accounts_shows_the_accounts_their_cutoff_and_the_periods
    get '/accounts'

    assert_equal 200, last_response.status
    %w[AMEX BBVA].each { |account| assert_includes last_response.body, account }
    assert_includes last_response.body, 'fin de mes'
    Dineritos::Dashboard.new.periods.each { |period| assert_includes last_response.body, app.new!.period_name(period) }
  end

  def test_dashboard_renders_the_shared_head
    get '/'

    assert_includes last_response.body, '<title>Prueba</title>'
    assert_includes last_response.body, 'fonts.googleapis.com/css2'
    assert_equal 1, last_response.body.scan('<meta charset').size
  end

  # The line of a thing that waits: [words, note, path].
  def home_line(words)
    line = last_response.body.scan(%r{<li>\s*<a href="[^"]*">\s*<p.*?</li>}m).find { |li| li.include?(words) }
    [line[%r{<p class="status \w+">(?:<span class="orbit".*?</span>)?(.*?)(?:\. <span class="note">.*)?</p>}m, 1],
     line[%r{<span class="note">(.*?)</span>}, 1],
     line[/<a href="(.*?)">/, 1]]
  end

  def test_dashboard_says_which_upload_waits_and_since_when
    api_upload('estado.pdf')
    classified('BBVA 2508.pdf')
    token = classified('AMEX 2508.pdf')
    File.utime(Time.new(2025, 10, 3, 9, 5), Time.new(2025, 10, 3, 9, 5), Dineritos::App.inbox.find(token).pdf)
    get '/'

    assert_equal ['estado.pdf: clasificando', nil, '/inbox'], home_line('estado.pdf')
    assert_match(/\ALlegó hoy a las \d\d:\d\d\z/, home_line('BBVA agosto 2025')[1])
    assert_equal ['AMEX agosto 2025: por confirmar', 'Llegó el 3 oct a las 09:05', '/inbox'],
                 home_line('AMEX agosto 2025')
  end

  # The worker can finish a job between its status and its line.
  def test_dashboard_has_words_for_a_corrida_in_each_status
    words = %w[queued running failed ok].map do |status|
      app.new!.job_line('AMEX', Dineritos::Jobs::Job.new(id: 'x', status:))[1]
    end

    assert_equal ['AMEX: en cola', 'AMEX: procesándose', 'AMEX: falló al procesarse', 'AMEX: listo'], words
  end

  # The time of the upload matters only while it waits for a click.
  def test_dashboard_says_what_is_wrong_with_each_upload
    period = Dineritos::Dashboard.new.periods.last
    statement('AMEX', '2508')
    classified('AMEX 2508.pdf')
    2.times { classified('BBVA 2508.pdf') }
    classified('CETES 2508.pdf')
    Dineritos::App.jobs.push(label: "BBVA #{period}") { nil }
    classified("BBVA #{period}.pdf")
    api_upload('estado.pdf')
    @worker.work_one
    get '/'

    ['AMEX agosto 2025: ya está en el ledger', 'BBVA agosto 2025: hay otro PDF del mismo estado de cuenta',
     "#{app.new!.home_name('BBVA', period)}: hay otro PDF del mismo estado de cuenta",
     'CETES agosto 2025: por confirmar', 'estado.pdf: falta decir de qué cuenta y mes es'].each do |words|
      assert_equal words,
                   home_line(words)&.first
    end
    assert_equal 1, last_response.body.scan('Llegó').size
    assert_equal Dineritos::App::INBOX_STATUS.keys.sort, Dineritos::App::HOME_UPLOADS.keys.sort
  end

  # Without the year, because the month is one of the two of Cuentas. It gives its place to the upload.
  def test_dashboard_says_which_statement_is_missing_and_since_when
    period = Dineritos::Dashboard.new.periods.last
    closed = Dineritos::AccountConfig.closing(period, nil)
    name = "AMEX #{app.new!.period_name(period).split.first}"
    ago = { 0 => 'hoy', 1 => 'ayer' }.fetch((Date.today - closed).to_i, "hace #{(Date.today - closed).to_i} días")
    get '/'

    words, note, path = home_line("Falta #{name}")
    assert_equal ["Falta #{name}", '/upload'], [words, path]
    assert_match(/\ACortó el #{closed.day} [a-z]{3}, #{ago}\z/, note)

    classified("AMEX #{period}.pdf")
    get '/'

    refute_includes last_response.body, "Falta #{name}"
    assert_equal '/inbox', home_line("#{name}: por confirmar")[2]
  end

  # Under /l/<id>/ every link of the dashboard carries the prefix, in each status.
  def test_dashboard_links_inside_the_ledger
    periods = Dineritos::Dashboard.new.periods
    path = Dineritos::Config.statement_path('AMEX', periods.first, 'beancount')
    statement('AMEX', periods.first)
    File.write(path, %(2026-01-03 * "OXXO"\n  Assets:AMEX  -5.00 MXN\n  Expenses:FIXME\n))
    failed = Dineritos::App.jobs.push(label: "BBVA #{periods.last}") { raise 'boom' }
    Dineritos::App.jobs.work_one
    queued = Dineritos::App.jobs.push(label: "AMEX #{periods.last}") { nil }
    api_upload('estado.pdf')

    get '/', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_equal [nil, "#{LEDGER_ROOT}/accounts/AMEX/#{periods.first}/review"],
                 home_line(': 1 movimiento por revisar').drop(1)
    assert_equal [nil, "#{LEDGER_ROOT}/jobs/#{failed.id}"], home_line('falló al procesarse').drop(1)
    assert_equal [nil, "#{LEDGER_ROOT}/jobs/#{queued.id}"], home_line('en cola').drop(1)
    assert_ledger_links(last_response.body)
  end

  # Through `rledger check`: the statement has nothing to review, and its balance fails.
  def test_dashboard_says_by_how_much_a_balance_fails
    period = Dineritos::Dashboard.new.periods.first
    statement('AMEX', period)
    File.write(Dineritos::Config.statement_path('AMEX', period, 'beancount'),
               "2026-02-01 balance Assets:BBVA  -377.00 MXN\n")
    transfers_ledger(%(include "accounts/AMEX/AMEX #{period}.beancount"\n))

    get '/'

    assert_equal [nil, "/accounts/AMEX/#{period}"], home_line('el saldo no cuadra por 377.00 MXN').drop(1)
  end

  # 100.00 and then a charge of 50.00 do not make the 20.00 of the PDF. Also while movements wait for Revisar.
  def test_dashboard_says_when_the_movements_do_not_add_up_to_the_pdf
    period = Dineritos::Dashboard.new.periods.first
    statement('AMEX', period)
    path = Dineritos::Config.statement_path('AMEX', period, 'beancount')
    data = { 'transactions' => [{ 'date' => '2026-01-03', 'description' => 'OXXO', 'amount' => -50 }],
             'opening_balance' => 100, 'closing_balance' => 20 }
    File.write(path.sub('.beancount', '.json'), JSON.generate(data))
    File.write(path, <<~BEANCOUNT)
      2026-02-01 balance Assets:BBVA  -30.00 MXN
      2026-01-03 * "OXXO"
        Assets:BBVA  0.00 MXN
        Expenses:FIXME
    BEANCOUNT
    transfers_ledger(%(include "accounts/AMEX/AMEX #{period}.beancount"\n))

    get '/'
    assert_equal "/accounts/AMEX/#{period}", home_line('porque sus movimientos no suman lo que dice el PDF').last
    get "/accounts/AMEX/#{period}/review"
    assert_includes last_response.body, 'la diferencia es de 30.00 MXN'
    get '/errors'
    assert_includes last_response.body, '; sus movimientos no suman lo que dice el PDF'

    File.write(path.sub('.beancount', '.json'), JSON.generate(data.merge('closing_balance' => 50)))
    get "/accounts/AMEX/#{period}/review"
    assert_includes last_response.body, 'Cuadra con el saldo del PDF'
  end

  # With a month missing before it, the line names the month and goes to the upload.
  def test_dashboard_names_the_month_that_is_missing_before_a_failed_balance
    first, last = Dineritos::Dashboard.new.periods
    gap = Date.strptime(first, '%y%m')
    statement('AMEX', (gap << 2).strftime('%y%m'))
    [first, last].each do |period|
      statement('AMEX', period)
      File.write(Dineritos::Config.statement_path('AMEX', period, 'beancount'),
                 "2026-02-01 balance Assets:BBVA  -377.00 MXN\n")
    end
    transfers_ledger([first, last].map { |period| %(include "accounts/AMEX/AMEX #{period}.beancount"\n) }.join)
    month = "#{Dineritos::Period::MONTHS[(gap << 1).month - 1]} #{(gap << 1).year}"

    get '/'

    links = last_response.body.scan(/el saldo no cuadra por 377.00 MXN porque falta #{month}/)
    assert_equal 2, links.size, 'the later statement fails for the same missing month'
    assert_equal '/upload', home_line("porque falta #{month}").last
    File.write(Dineritos::Config.statement_path('AMEX', last, 'beancount'),
               %(2026-01-03 * "OXXO"\n  Assets:BBVA  0.00 MXN\n  Expenses:FIXME\n), mode: 'a')
    get '/'
    assert_equal '/upload', home_line("AMEX #{Dineritos::Period::MONTHS[last[2, 2].to_i - 1]}: el saldo no").last,
                 'also while movements wait for Revisar'
    get '/errors'
    assert_includes last_response.body, "; falta #{month}."
    get '/accounts'
    assert_includes last_response.body, ">falta #{month}: 377.00 MXN</a>"
  end

  # The errors of the ledger are one line, without the failed balance that its statement says.
  def test_dashboard_counts_the_errors_that_no_statement_says
    period = Dineritos::Dashboard.new.periods.first
    statement('AMEX', period)
    File.write(Dineritos::Config.statement_path('AMEX', period, 'beancount'),
               "2026-02-01 balance Assets:BBVA  -377.00 MXN\n")
    include_line = %(include "accounts/AMEX/AMEX #{period}.beancount"\n)
    transfers_ledger(include_line)
    get '/'

    refute_includes last_response.body, 'en el ledger'

    transfers_ledger("#{include_line}2026-01-02 balance Assets:BBVA  5.00 MXN\n")
    get '/', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_equal ['Un error en el ledger', nil, "#{LEDGER_ROOT}/errors"], home_line('en el ledger')
  end

  # What the page says on a day, with no tags.
  def home_words(day)
    Date.stub(:today, day) { get '/', {}, 'SCRIPT_NAME' => LEDGER_ROOT }
    assert_ledger_links(last_response.body)
    last_response.body[%r{<section class="in-words">.*?</section>}m].gsub(/<[^>]+>/, '').split.join(' ')
  end

  # Ten dollars that go from 170 to 200 pesos in 2026, so the net worth grows by more than what is left.
  YEARS = <<~BEANCOUNT
    2025-01-01 open Income:Salario
    2025-01-01 open Expenses:Comida
    2025-10-01 price USD 17.00 MXN
    2026-03-01 price USD 20.00 MXN
    2025-10-05 * "Dólares"
      Assets:BBVA          10.00 USD
      Income:Salario      -10.00 USD
    2026-01-15 * "Pago"
      Assets:BBVA        5000.50 MXN
      Income:Salario    -5000.50 MXN
    2026-02-01 * "Tacos"
      Liabilities:Amex   -200.25 MXN
      Expenses:Comida     200.25 MXN
  BEANCOUNT

  # Through rledger: the growth is what is left of the year, and the rest.
  def test_dashboard_says_the_net_worth_and_why_it_changed
    transfers_ledger(YEARS)

    assert_equal 'Tu patrimonio neto es: 5,000.25 Es 4,830.25 más que al cerrar 2025. ' \
                 'Este año ganaste 5,000.50 y gastaste 200.25. ' \
                 'El resto son cambios de precio, el dólar y otros ajustes, que sumaron 30.00.',
                 home_words(Date.new(2026, 6, 15))
    ['/patrimonio', '/patrimonio?period=2025-12', '/journal?account=Income&amp;period=2026',
     '/journal?account=Expenses&amp;period=2026'].each do |path|
      assert_includes last_response.body[/<section class="in-words">.*/m], %(<a href="#{LEDGER_ROOT}#{path}">)
    end
  end

  # Through rledger: each month is the total of Patrimonio on its last day, at the price of that day.
  def test_dashboard_draws_the_net_worth_of_each_month
    transfers_ledger(YEARS)
    home_words(Date.new(2026, 6, 15))
    strip = %r{<a href="(.*?)" style="--x: ([\d.]+)%; --y: ([\d.]+)%"><span class="tip">(.*?): <b>(.*?)</b>}
    tips = last_response.body.scan(strip)
    amounts = tips.map { |tip| tip.last(2) }

    assert_equal [['nov 2025', '170.00'], ['dic 2025', '170.00'], ['ene 2026', '5,170.50'], ['feb 2026', '4,970.25'],
                  ['mar 2026', '5,000.25'], ['abr 2026', '5,000.25'], ['may 2026', '5,000.25'], ['Hoy', '5,000.25']],
                 amounts
    assert_equal ["#{LEDGER_ROOT}/patrimonio?period=2025-11", '6.25', '97.17'], tips.first.first(3)
    assert_equal ["#{LEDGER_ROOT}/patrimonio", '93.75'], tips.last.first(2)
    names = last_response.body.scan(%r{<span class="name" aria-hidden="true">(.*?)</span>}).flatten
    assert_equal ['nov 2025', 'feb', 'Hoy'], names
    assert_includes last_response.body, 'Últimos 7 meses'

    home_words(Date.new(2027, 6, 15))
    assert_includes last_response.body, 'Últimos 12 meses'
  end

  def test_dashboard_draws_no_line_with_two_points
    transfers_ledger(YEARS)
    home_words(Date.new(2025, 12, 15))

    refute_includes last_response.body, 'class="trend"'
  end

  def test_dashboard_says_when_the_net_worth_went_down
    transfers_ledger(<<~BEANCOUNT)
      #{YEARS}
      2026-04-01 price USD 10.00 MXN
      2026-04-02 * "Coche"
        Assets:BBVA       -6000.00 MXN
        Expenses:Comida    6000.00 MXN
    BEANCOUNT
    words = home_words(Date.new(2026, 6, 15))

    assert_includes words, 'Es 1,269.75 menos que al cerrar 2025.'
    assert_includes words, 'que restaron 70.00.'
  end

  # A salary that waits for Revisar is no negative spending. What is left of the year still counts it.
  def test_dashboard_tells_the_unclassified_movements_apart
    waiting = lambda do |date, amount|
      <<~BEANCOUNT
        #{date} * "Nómina"
          Assets:BBVA   #{amount} MXN
          Expenses:FIXME
      BEANCOUNT
    end
    transfers_ledger("#{YEARS}2025-01-01 open Expenses:FIXME\n#{waiting.call('2026-03-10', 1000)}")

    assert_includes home_words(Date.new(2026, 6, 15)),
                    'Este año ganaste 5,000.50 y gastaste 200.25. Los movimientos sin clasificar sumaron 1,000.00. ' \
                    'El resto son cambios de precio, el dólar y otros ajustes, que sumaron 30.00.'
    assert_includes last_response.body, "#{LEDGER_ROOT}/journal?account=Expenses:FIXME&amp;period=2026"

    transfers_ledger("2026-01-01 open Expenses:FIXME\n#{waiting.call('2026-01-05', -300)}")
    assert_includes home_words(Date.new(2026, 1, 15)),
                    'Este año ganaste 0.00 y gastaste 0.00. Los movimientos sin clasificar restaron 300.00. ' \
                    'Hasta ahora gastaste 300.00 más de lo que ganaste.'
  end

  # A donation goes to Equity: it is not income, and it is not a change of price.
  def test_dashboard_says_what_entered_without_being_income
    donation = <<~BEANCOUNT
      2025-01-01 open Equity:Donaciones
      2025-01-01 open Assets:Casa
      2026-03-10 * "Casa"
        Assets:Casa          1000.00 MXN
        Equity:Donaciones   -1000.00 MXN
    BEANCOUNT
    transfers_ledger("#{YEARS}#{donation}")
    words = home_words(Date.new(2026, 6, 15))

    assert_includes words, 'Es 5,830.25 más que al cerrar 2025. Este año ganaste 5,000.50 y gastaste 200.25. ' \
                           'Además, entraron 1,000.00 que fueron contribuciones a capital. ' \
                           'El resto son cambios de precio, el dólar y otros ajustes, que sumaron 30.00.'
    assert_includes last_response.body, "#{LEDGER_ROOT}/journal?account=Equity&amp;period=2026"

    transfers_ledger("#{YEARS}#{donation.gsub(/-?1000/) { |n| -n.to_i }}")
    assert_includes home_words(Date.new(2026, 6, 15)), 'Además, salieron 1,000.00 que fueron retiros de capital.'
  end

  # In January the new year has no statements, so the page tells the one that closed until February.
  def test_dashboard_tells_the_closed_year_in_january
    transfers_ledger(<<~BEANCOUNT)
      #{YEARS}
      2027-01-02 * "Tacos"
        Liabilities:Amex   -100.00 MXN
        Expenses:Comida     100.00 MXN
    BEANCOUNT

    assert_equal 'Tu patrimonio neto es: 4,900.25 En 2026 subió 4,830.25. Ganaste 5,000.50 y gastaste 200.25. ' \
                 'El resto son cambios de precio, el dólar y otros ajustes, que sumaron 30.00.',
                 home_words(Date.new(2027, 1, 31))
    assert_equal 'Tu patrimonio neto es: 4,900.25 Es 100.00 menos que al cerrar 2026. ' \
                 'Este año ganaste 0.00 y gastaste 100.00.', home_words(Date.new(2027, 2, 1))
  end

  # The first month of a ledger has only some accounts, so there is nothing to compare with.
  def test_dashboard_compares_nothing_in_the_first_year
    transfers_ledger(<<~BEANCOUNT)
      2025-01-01 open Income:Salario
      2025-01-01 open Expenses:Comida
      2025-12-31 * "Antes"
        Assets:BBVA        1000.00 MXN
        Income:Salario    -1000.00 MXN
      2026-01-01 * "Pago"
        Assets:BBVA        5000.50 MXN
        Income:Salario    -5000.50 MXN
      2026-01-01 * "Tacos"
        Liabilities:Amex   -200.25 MXN
        Expenses:Comida     200.25 MXN
    BEANCOUNT

    assert_equal 'Tu patrimonio neto es: 5,800.25 Este año ganaste 5,000.50 y gastaste 200.25. ' \
                 'Hasta ahora te quedan 4,800.25.', home_words(Date.new(2026, 6, 15))
    assert_includes home_words(Date.new(2026, 1, 15)), 'En 2025 ganaste 1,000.00 y gastaste 0.00. Te quedaron 1,000.00.'
  end

  def test_dashboard_says_by_how_much_the_year_is_short_and_what_has_no_price
    transfers_ledger(<<~BEANCOUNT)
      2026-01-01 open Expenses:Comida
      2026-01-01 * "Tacos"
        Liabilities:Amex   -200.25 MXN
        Expenses:Comida     200.25 MXN
      2026-01-01 * "Dólares"
        Assets:BBVA          10.00 USD
        Expenses:Comida     -10.00 USD
    BEANCOUNT
    words = home_words(Date.new(2026, 1, 15))

    assert_includes words, 'Este año ganaste 0.00 y gastaste 200.25. Hasta ahora gastaste 200.25 más de lo que ganaste.'
    assert_includes words, 'fuera de la suma: USD.'
  end

  # Both sides of a transfer between two statements post to Assets:Transfers, through rledger.
  def test_dashboard_points_to_a_transfer_without_its_other_side
    transfers_ledger(<<~BEANCOUNT)
      2026-01-14 * "Pago TDC Amex"
        Assets:BBVA       -10000.00 MXN
        Assets:Transfers   10000.00 MXN
    BEANCOUNT

    get '/'

    words, _, path = home_line('sin pareja')
    assert_equal 'Transferencias sin pareja: 10,000.00 MXN', words
    assert_equal '/journal?account=Assets%3ATransfers&amp;period=all', path
  end

  # A card that is not in the ledger: out of the net worth, and no withdrawal of capital.
  def test_dashboard_asks_for_the_statement_of_a_card_that_got_a_payment
    today = Date.new(2026, 12, 20)
    day = today - 10
    paid = lambda do |date|
      <<~BEANCOUNT
        #{date} * "Pago"
          Assets:BBVA                 -3920.00 MXN
          Equity:Tarjetas-sin-subir    3920.00 MXN
      BEANCOUNT
    end
    opens = "2000-01-01 open Equity:Tarjetas-sin-subir\n"
    transfers_ledger(opens + paid.call(day))
    words = home_words(today)
    assert_equal ['Falta el estado de cuenta de una tarjeta: le pagaste 3,920.00', nil, "#{LEDGER_ROOT}/upload"],
                 home_line('de una tarjeta')
    assert_includes words, 'También pagaste 3,920.00 de tarjetas que no están aquí.'
    assert_includes words, 'gastaste 3,920.00 más de lo que ganaste'
    refute_includes words, 'capital'

    transfers_ledger(opens + paid.call(day) + <<~BEANCOUNT)
      #{day + 1} * "Su pago"
        Liabilities:Amex             3920.00 MXN
        Equity:Tarjetas-sin-subir   -3920.00 MXN
    BEANCOUNT
    refute_includes home_words(today), 'de tarjetas que no están aquí'
    transfers_ledger(opens + paid.call(day - 80))
    home_words(today)
    refute_includes last_response.body, 'Falta el estado de cuenta de una tarjeta'
  end

  def test_dashboard_says_nothing_once_each_transfer_has_both_sides
    transfers_ledger(<<~BEANCOUNT)
      2026-01-14 * "Pago TDC Amex"
        Assets:BBVA       -10000.00 MXN
        Assets:Transfers   10000.00 MXN
      2026-01-15 * "Pago de TDC Amex"
        Liabilities:Amex   10000.00 MXN
        Assets:Transfers  -10000.00 MXN
    BEANCOUNT

    get '/'

    refute_includes last_response.body, 'sin pareja'
  end

  # Without rledger, or with a ledger that it refuses, the page still says what waits, and why
  # there are no figures.
  def test_dashboard_without_reports_still_serves
    Dineritos::Reports.stub(:opening, ->(*, **) { raise Dineritos::Reports::Error, 'sin rledger' }) { get '/' }

    assert_equal 200, last_response.status
    assert_includes last_response.body, 'Falta AMEX'
    assert_includes last_response.body, '<p class="error" role="alert">sin rledger</p>'
    refute_includes last_response.body, 'patrimonio neto'
  end

  def test_dashboard_follows_the_classifier
    api_upload('estado.pdf')
    get '/'
    assert_includes last_response.body, POLLS

    @worker.work_one
    get '/'
    refute_includes last_response.body, 'name="poll"'
  end

  def test_dashboard_polls_only_while_a_statement_is_in_a_corrida
    get '/'
    refute_includes last_response.body, 'name="poll"'

    Dineritos::App.jobs.push(label: "BBVA #{Dineritos::Dashboard.new.periods.last}") { nil }
    get '/'

    assert_includes last_response.body, POLLS
    refute_includes last_response.body, 'http-equiv="refresh"'
  end

  # The newest job of a statement wins: a retry in the queue hides the failure before it.
  def test_dashboard_shows_a_retry_over_the_failure_before_it
    label = "BBVA #{Dineritos::Dashboard.new.periods.last}"
    Dineritos::App.jobs.push(label:) { raise 'boom' }
    Dineritos::App.jobs.work_one
    retry_job = Dineritos::App.jobs.push(label:) { nil }

    get '/'

    assert_equal "/jobs/#{retry_job.id}", home_line('en cola').last
    refute_includes last_response.body, 'falló'
  end

  def test_subidas_shows_the_month_usage_of_the_owner_against_the_cap
    spend(1_200_000)

    get '/inbox'

    assert_includes last_response.body, 'Uso del mes: 1.20 de 3.00 USD'
  end

  # The web form: one or more PDFs into the Bandeja, like the Shortcut.
  def test_upload_form_takes_several_pdfs
    get '/upload'

    assert_includes last_response.body, 'name="pdf[]"'
    assert_includes last_response.body, ' multiple'
  end

  def test_a_web_upload_of_several_pdfs_goes_to_the_inbox_before_the_model
    post '/upload', pdf: [pdf_upload('AMEX 2508.pdf'), pdf_upload('estado.pdf')]

    assert_equal 303, last_response.status
    assert_equal '/inbox', URI(last_response.location).path
    assert_equal ['AMEX 2508.pdf', 'estado.pdf'], Dineritos::App.inbox.items.map(&:filename).sort
    assert_empty @client.extractions
  end

  def test_a_web_upload_queues_the_classification
    @client.classification = { 'account' => 'BBVA', 'period_start' => '2026-07-24', 'period_end' => '2026-08-23' }
    post '/upload', pdf: [pdf_upload('estado.pdf')]

    @worker.work_one

    assert_equal %w[BBVA 2608], Dineritos::App.inbox.items.first.answer.values_at('account', 'period')
  end

  def test_a_filename_with_accents_shows_in_the_inbox
    post '/upload', pdf: [pdf_upload('estado.pdf', name: 'Estado de cuenta – agosto.pdf')]

    get '/inbox'

    assert_includes last_response.body, 'Estado de cuenta – agosto.pdf'
  end

  def test_upload_page_links_inside_the_ledger
    get '/upload', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_includes last_response.body, %(action="#{LEDGER_ROOT}/upload")
    assert_ledger_links(last_response.body)
  end

  def test_upload_without_a_file_is_rejected
    post '/upload'

    assert_equal 422, last_response.status
  end

  def test_upload_of_a_non_pdf_is_rejected
    post '/upload', pdf: [pdf_upload('foto.png', name: 'foto.png')]

    assert_equal 422, last_response.status
  end

  def test_one_non_pdf_among_several_saves_nothing
    post '/upload', pdf: [pdf_upload('AMEX 2508.pdf'), pdf_upload('foto.png', name: 'foto.png')]

    assert_equal 422, last_response.status
    assert_empty Dineritos::App.inbox.items
  end

  # A refusal is the form again, with what went wrong, not a bare page.
  def test_a_refused_upload_shows_the_form_again_and_names_the_file
    post '/upload', pdf: [pdf_upload('AMEX 2508.pdf'), pdf_upload('foto.png', name: 'foto.png')]

    assert_includes last_response.body, '<p class="error" role="alert">No se subió nada: foto.png no es PDF.</p>'
    assert_includes last_response.body, 'name="pdf[]"'
  end

  def test_upload_page_has_its_title_and_says_the_next_statement_goes_on_its_own
    get '/upload'

    assert_includes last_response.body, '<title>Subir estado de cuenta</title>'
    assert_includes last_response.body, 'El siguiente estado de cuenta de cada cuenta se procesa solo'
    refute_includes last_response.body, 'Vamos a ver'
    refute_includes last_response.body, 'Conecta tu repo'
  end

  def test_at_the_cap_the_upload_page_says_so
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)

    get '/upload'

    assert_includes last_response.body, 'Llegaste al límite del mes (3.00 de 3.00 USD). Hasta el 1 de'
  end

  # A named file needs no model, so it does not wait behind the uploads that do.
  def test_a_named_file_has_its_answer_at_the_upload
    post '/upload', pdf: [pdf_upload('AMEX 2508.pdf')]

    assert_equal %w[AMEX 2508], Dineritos::App.inbox.items.first.answer.values_at('account', 'period')
  end

  def test_upload_page_without_a_model_key_says_so_before_the_upload
    Dineritos::App.client = nil
    without_env('OPENAI_API_KEY') { get '/upload' }

    assert_includes last_response.body, 'OPENAI_API_KEY'
    assert_includes last_response.body, 'Clave YYMM.pdf'
  end

  def test_upload_page_with_a_model_key_has_no_warning
    get '/upload'

    refute_includes last_response.body, 'OPENAI_API_KEY'
  end

  def test_the_buttons_that_wait_say_so
    get '/upload'
    assert_includes last_response.body, 'data-busy="Subiendo…"'

    classified('AMEX 2508.pdf')
    get '/inbox'
    assert_includes last_response.body, 'data-busy="Procesando…"'
    assert_includes last_response.body, 'data-busy="Guardando…"'
  end

  # The Shortcut's way in. Login finds the token, and the route checks its scope.
  def test_api_upload_refuses_a_token_that_only_reads
    post '/api/upload', { pdf: pdf_upload('estado.pdf') }, 'dineritos.api_scope' => 'read'

    assert_equal 401, last_response.status
    assert_equal({ 'error' => 'Token inválido' }, JSON.parse(last_response.body))
    assert_empty Dineritos::App.inbox.items
  end

  def test_api_upload_saves_the_pdf_and_answers_before_the_model
    api_post pdf: pdf_upload('estado.pdf')

    assert_equal 202, last_response.status
    assert_equal 'application/json', last_response.media_type
    assert_equal ['estado.pdf'], Dineritos::App.inbox.items.map(&:filename)
    assert_empty @client.extractions
  end

  # /api/ has no ledger prefix, so the link names the ledger of the token.
  # From APP_URL, as the sign-in links: never from the request's Host header.
  def test_api_upload_links_the_inbox_of_its_ledger
    with_env('APP_URL' => 'https://dineritos.test') do
      api_post({ pdf: pdf_upload('estado.pdf') }, 'HTTP_HOST' => 'otro.example')
    end

    assert_equal({ 'inbox' => 'https://dineritos.test/l/test/inbox' }, JSON.parse(last_response.body))
  end

  def test_api_upload_queues_the_classification
    @client.classification = { 'account' => 'BBVA', 'period_start' => '2026-07-24', 'period_end' => '2026-08-23' }
    api_post pdf: pdf_upload('estado.pdf')

    @worker.work_one

    answer = Dineritos::App.inbox.items.first.answer
    assert_equal %w[BBVA 2608 2026-08-23], answer.values_at('account', 'period', 'period_end')
  end

  def test_api_upload_of_a_non_pdf_answers_with_a_json_error
    api_post pdf: pdf_upload('foto.png', name: 'foto.png')

    assert_equal 422, last_response.status
    assert_equal({ 'error' => 'Sube un PDF' }, JSON.parse(last_response.body))
    assert_empty Dineritos::App.inbox.items
  end

  # Classification.
  def test_a_known_filename_needs_no_model
    Dineritos::App.client = nil
    without_env('OPENAI_API_KEY') { classified('AMEX 2508.pdf') }

    assert_equal %w[AMEX 2508], Dineritos::App.inbox.items.first.answer.values_at('account', 'period')
  end

  def test_the_missing_variable_is_the_one_of_the_provider_in_use
    Dineritos::App.client = nil

    with_env('LLM_PROVIDER' => 'anthropic', 'ANTHROPIC_API_KEY' => nil) { classified('estado.pdf') }

    assert_equal({ 'error' => 'Falta ANTHROPIC_API_KEY' }, Dineritos::App.inbox.items.first.answer)
  end

  # The Bandeja page.
  def test_an_empty_inbox_says_where_uploads_come_from
    get '/inbox'

    assert_equal 200, last_response.status
    assert_includes last_response.body, 'Nada pendiente'
    refute_includes last_response.body, 'Anteriores'
    refute_includes last_response.body, '<form method="post" action="/inbox/process"'
  end

  def test_an_upload_being_classified_shows_and_the_page_polls
    api_upload('estado.pdf')

    get '/inbox'

    assert_includes last_response.body, 'estado.pdf'
    assert_includes last_response.body, %(<span class="status running">#{ORBIT}clasificando</span>)
    assert_includes last_response.body, POLLS
  end

  # "corriendo" never outlives its job.
  def test_the_inbox_polls_while_its_only_rows_are_in_a_corrida
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    Dineritos::App.jobs.all.first.status = 'running'

    get '/inbox'

    assert_includes last_response.body, %(<span class="status running">#{ORBIT}corriendo</span>)
    assert_includes last_response.body, POLLS
  end

  # poll.js stops once the person types, so a row to edit no longer stops the page from following.
  def test_the_inbox_polls_while_a_row_can_be_edited
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    classified('BBVA 2508.pdf')

    get '/inbox'

    assert_includes last_response.body, POLLS
  end

  def test_a_classified_upload_is_ready_with_its_guess_filled_in
    @client.classification = { 'account' => 'BBVA', 'period_start' => '2026-07-24', 'period_end' => '2026-08-23' }
    token = classified('estado.pdf')

    get '/inbox'

    assert_includes last_response.body, '<span class="status missing">por confirmar</span>'
    assert_match(/value="BBVA"\s+selected/, last_response.body)
    assert_includes last_response.body, %(name="period[#{token}]" value="2608")
    assert_includes last_response.body, 'estado.pdf, 2026-07-24 a 2026-08-23'
    assert_includes last_response.body, %(name="tokens" value="#{token}" data-busy="Procesando…">Procesar</button>)
    refute_includes last_response.body, 'Procesar los listos'
    refute_includes last_response.body, 'name="poll"'
  end

  # Llenar a mano, or Corregir, opens the sheet of the upload: its PDF beside the fields.
  def test_each_waiting_upload_has_a_sheet_with_its_pdf
    token = classified('estado.pdf')

    get '/inbox'

    body = last_response.body
    assert_includes body, %(data-sheet="sheet-#{token}">Llenar a mano</button>)
    assert_includes body, %(<dialog class="sheet" id="sheet-#{token}")
    assert_includes body, %(<iframe src="/inbox/#{token}/pdf")
    assert_includes body, %(name="account[#{token}]")
  end

  def test_the_pdf_of_an_upload_opens_in_its_sheet
    token = classified('estado.pdf')

    get "/inbox/#{token}/pdf"

    assert_equal 200, last_response.status
    assert_equal 'application/pdf', last_response.content_type
    assert last_response.body.start_with?("%PDF-1.4\n")
  end

  def test_the_pdf_of_an_unknown_upload_is_not_found
    get '/inbox/0123456789abcdef/pdf'

    assert_equal 404, last_response.status
  end

  # The browser checks the two fields before the server does, and the focus starts on Cuenta.
  def test_the_sheet_checks_its_fields_and_starts_on_cuenta
    token = classified('estado.pdf')

    get '/inbox'

    body = last_response.body
    assert_includes body, %(<select id="sheet-#{token}-account" name="account[#{token}]" required autofocus>)
    assert_includes body, 'required pattern="\d{4}"'
  end

  # The person can correct the answer to a statement that exists, so the box is always there.
  def test_the_sheet_always_offers_sobrescribir
    token = classified('estado.pdf')

    get '/inbox'

    assert_includes last_response.body, %(<input type="checkbox" name="overwrite[#{token}]" value="1">)
  end

  # Descartar loses the PDF: it asks once more, and it needs no field.
  def test_descartar_asks_once_more
    classified('estado.pdf')

    get '/inbox'

    assert_includes last_response.body, '<button type="button" data-confirm>Descartar</button>'
    assert_includes last_response.body, 'formaction="/inbox/discard" formnovalidate>Sí, descartar</button>'
  end

  # A refused sheet opens again with what the person chose and what went wrong. The page is the
  # answer to a POST, so it does not poll.
  def test_a_refused_sheet_opens_again_with_the_message_and_the_values
    token = classified('AMEX 2508.pdf')

    process(token, 'BBVA', '25-08')

    assert_equal 422, last_response.status
    body = last_response.body
    assert_includes body, %(<dialog class="sheet" id="sheet-#{token}" aria-labelledby="sheet-#{token}-title" data-open>)
    assert_includes body, '<p class="error" role="alert">El periodo va como AAMM: 2607 es julio de 2026.</p>'
    assert_includes body, '<option value="BBVA" selected>'
    assert_includes body, 'value="25-08"'
    refute_includes body, 'name="poll"'
  end

  # A row's button has no fields: the message goes over the list.
  def test_a_refused_button_shows_the_message_over_the_list
    post '/inbox/discard', token: 'a' * 16

    assert_equal 422, last_response.status
    assert_includes last_response.body, '<p class="error" role="alert">Esa subida ya no está pendiente.</p>'
    refute_includes last_response.body, 'data-open'
  end

  # Newest upload first, and an upload keeps its place when it leaves for its corrida.
  def test_the_list_keeps_its_order_while_an_upload_goes_through_its_corrida
    older = classified('AMEX 2508.pdf')
    newer = classified('BBVA 2508.pdf')
    File.utime(Time.now - 60, Time.now - 60, Dineritos::App.inbox.find(older).pdf)
    get '/inbox'
    assert_operator last_response.body.index('<b>BBVA</b>'), :<, last_response.body.index('<b>AMEX</b>')

    process(older, 'AMEX', '2508')
    Dineritos::App.jobs.work_one
    get '/inbox'

    assert_equal [newer], Dineritos::App.inbox.items.map(&:token)
    assert_operator last_response.body.index('<b>BBVA</b>'), :<, last_response.body.index('<b>AMEX</b>')
  end

  def test_an_unknown_account_selects_nothing_but_keeps_the_period
    @client.classification = { 'account' => 'unknown', 'period_start' => '2026-07-24', 'period_end' => '2026-08-23' }
    token = classified('estado.pdf')

    get '/inbox'

    assert_includes last_response.body, '<span class="status missing">sin identificar</span>'
    refute_match(/selected/, last_response.body)
    assert_includes last_response.body, %(name="period[#{token}]" value="2608")
  end

  def test_only_the_ready_uploads_go_into_process_the_ready_ones
    ready = classified('AMEX 2508.pdf')
    also_ready = classified('BBVA 2508.pdf')
    unknown = classified('estado.pdf')

    get '/inbox'

    all = last_response.body[/name="tokens" value="([^"]*)" data-busy="Procesando…">Procesar los listos/, 1]
    assert_equal [ready, also_ready].sort, all.split.sort
    assert_includes last_response.body, '<span class="status missing">sin identificar</span>'
    refute_includes all, unknown
  end

  # A button on a row sends no fields: the classifier's answer goes.
  def test_procesar_on_a_row_takes_the_answer_and_comes_back_to_the_bandeja
    token = classified('AMEX 2508.pdf')

    post '/inbox/process', tokens: token

    assert_equal '/inbox', URI(last_response.location).path
    assert_equal([['AMEX 2508', token]], Dineritos::App.jobs.all.map { |job| [job.label, job.token] })
  end

  def test_an_upload_of_an_existing_statement_offers_to_overwrite
    statement('AMEX', '2508')
    token = classified('AMEX 2508.pdf')

    get '/inbox'

    assert_includes last_response.body, '<span class="status missing">ya existe</span>'
    assert_includes last_response.body, %(<input type="hidden" name="overwrite[#{token}]" value="1">)
    refute_includes last_response.body, 'Procesar los listos'
  end

  # A failed row of a statement that exists by now: without the box, Procesar could only fail again.
  def test_a_failed_upload_of_an_existing_statement_still_offers_to_overwrite
    token = classified('AMEX 2508.pdf')
    failed_job(token)
    statement('AMEX', '2508')

    get '/inbox'

    assert_includes last_response.body, %(<input type="hidden" name="overwrite[#{token}]" value="1">)
  end

  # The job would refuse the statement: no corrida, and the page says what to do.
  def test_processing_an_existing_statement_without_sobrescribir_queues_nothing
    statement('AMEX', '2508')
    token = classified('AMEX 2508.pdf')

    process(token, 'AMEX', '2508')

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'AMEX agosto 2025 ya existe: marca Sobrescribir.'
    assert_empty Dineritos::App.jobs.all
  end

  # A stale sheet or a second tab: the upload is already in a corrida.
  def test_procesar_refuses_an_upload_that_a_corrida_holds
    token = classified('AMEX 2508.pdf')
    process(token, 'AMEX', '2508')

    process(token, 'AMEX', '2508')

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'AMEX 2508.pdf ya está en una corrida.'
    assert_equal 1, Dineritos::App.jobs.all.size
  end

  # A refusal answers a POST, which poll.js cannot fetch again: the page is still, so nothing moves.
  def test_a_refused_page_shows_a_running_corrida_without_the_orbit
    token = classified('AMEX 2508.pdf')
    process(token, 'AMEX', '2508')
    Dineritos::App.jobs.all.first.status = 'running'

    process(token, 'AMEX', '2508')

    assert_includes last_response.body, '<span class="status running">corriendo</span>'
  end

  def test_procesar_refuses_a_statement_already_in_a_corrida
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    other = classified('estado.pdf')

    process(other, 'AMEX', '2508')

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'Ya hay una corrida de AMEX agosto 2025: espera a que termine.'
    assert_equal 1, Dineritos::App.jobs.all.size
  end

  def test_a_twin_of_an_upload_in_a_corrida_offers_no_procesar
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    twin = classified('AMEX 2508.pdf')

    get '/inbox'

    assert_includes last_response.body, '<p class="sub">Ya hay una corrida de AMEX agosto 2025.</p>'
    refute_includes last_response.body, %(<button type="submit" name="tokens" value="#{twin}" data-busy="Procesando…">)
  end

  def test_descartar_refuses_an_upload_that_a_corrida_holds
    token = classified('AMEX 2508.pdf')
    process(token, 'AMEX', '2508')

    post '/inbox/discard', token: token

    assert_equal 422, last_response.status
    assert Dineritos::App.inbox.find(token)
  end

  def test_two_uploads_of_one_statement_are_both_marked
    classified('AMEX 2508.pdf')
    classified('AMEX 2508.pdf')

    get '/inbox'

    assert_equal 2, last_response.body.scan('<p class="state"><span class="status missing">repetido</span>').size
    refute_includes last_response.body, 'Procesar los listos'
  end

  def test_a_classifier_error_shows_with_its_message_and_offers_only_to_save_the_pdf
    Dineritos::App.client = nil
    without_env('OPENAI_API_KEY') do
      classified('estado.pdf')
      get '/inbox'
    end

    assert_includes last_response.body, '<span class="status failed">no se clasificó</span>'
    assert_includes last_response.body, 'Falta OPENAI_API_KEY'
    refute_includes last_response.body, '>Procesar<'
    refute_includes last_response.body, 'Clasificar otra vez'
    assert_includes last_response.body, 'Guardar solo el PDF'
  end

  # Classified at the cap, the upload kept "Límite del mes". In the next month the model answers it.
  def test_an_upload_that_was_not_classified_can_be_classified_again
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)
    token = classified('estado.pdf')
    Dineritos::DB.execute('DELETE FROM usage') # a new month
    get '/inbox'
    assert_includes last_response.body, %(formaction="/inbox/classify")
    @client.classification = bbva('2026-07-24', '2026-08-23')

    post '/inbox/classify', token: token
    @worker.work_one

    assert_equal 303, last_response.status
    assert_equal %w[BBVA 2608], Dineritos::App.inbox.find(token).answer.values_at('account', 'period')
  end

  # Llenar a mano before the classifier answers: the choice stays, and the model reads nothing.
  def test_a_choice_made_while_classifying_stays
    @client.classification = bbva('2026-07-24', '2026-08-23')
    token = api_upload('estado.pdf')

    process(token, 'AMEX', '2508')
    @worker.work_one

    assert_equal %w[AMEX 2508], Dineritos::App.inbox.find(token).answer.values_at('account', 'period')
    refute_includes @client.extractions, 'statement_classification'
  end

  # Only an answer that failed: another model call would cost money for the same answer.
  def test_an_answer_that_did_not_fail_is_not_asked_again
    token = classified('AMEX 2508.pdf')

    post '/inbox/classify', token: token

    assert_equal 422, last_response.status
    assert Dineritos::App.inbox.find(token).answer
  end

  # The upload stays while its job holds it, so the person sees where it went. Nothing on its row can change it.
  def test_an_upload_in_a_corrida_links_to_it_and_has_no_buttons
    token = classified('AMEX 2508.pdf')
    process(token, 'AMEX', '2508')
    job = Dineritos::App.jobs.all.first

    get '/inbox'

    body = last_response.body
    assert_includes body, 'AMEX 2508.pdf'
    assert_includes body, %(<span class="status queued">en cola</span>)
    assert_includes body, %(href="/jobs/#{job.id}">Ver corrida</a>)
    refute_includes body, %(value="#{token}")
    refute_includes body, 'Nada pendiente'
  end

  def test_an_upload_in_a_corrida_waits_for_nobody
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')

    get '/'

    refute_includes last_response.body, 'por confirmar'
  end

  def test_a_processed_upload_stays_with_what_to_do_next
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    job = Dineritos::App.jobs.work_one

    get '/inbox'

    body = last_response.body
    assert_includes body, '<b>AMEX</b> agosto 2025'
    assert_includes body, '<span class="status missing">1 por revisar</span>'
    assert_includes body, '<a class="button" href="/accounts/AMEX/2508/review">Revisar</a>'
    assert_includes body, %(href="/jobs/#{job.id}">terminó el)
    assert_operator body.index('Nada pendiente'), :<, body.index('<h2>Anteriores</h2>')
  end

  def test_a_processed_statement_with_nothing_to_review_is_listo
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    Dineritos::App.jobs.work_one
    statement('AMEX', '2508') # every row classified since

    get '/inbox'

    assert_includes last_response.body, '<span class="status received">listo</span>'
    assert_includes last_response.body, '<a class="button" href="/accounts/AMEX/2508">Ver</a>'
  end

  # A job that fails after the extraction leaves the directory without its PDF: nothing to retry.
  def test_a_failed_upload_keeps_its_error_and_loses_its_buttons_once_its_pdf_is_gone
    token = classified('AMEX 2508.pdf')
    job_id = failed_job(token)
    error = '<p class="sub loud">OpenAI llegó a su límite de uso: reintenta en un minuto.</p>'
    get '/inbox'
    assert_includes last_response.body, error
    assert_includes last_response.body, '>Reintentar</button>'

    File.delete(Dineritos::App.inbox.find(token).pdf)
    get '/inbox'

    assert_includes last_response.body, error
    assert_includes last_response.body, %(href="/jobs/#{job_id}">Ver corrida</a>)
    assert_includes last_response.body, '<span class="status failed">falló</span>'
    refute_includes last_response.body, 'Reintentar'
  end

  # The PDF goes after the extraction, but the corrida still commits and makes Revisar's guesses:
  # the page follows it until it ends, so the upload never leaves the page with no trace.
  def test_a_corrida_still_running_after_its_pdf_is_gone_stays_on_the_page
    token = classified('AMEX 2508.pdf')
    process(token, 'AMEX', '2508')
    job = Dineritos::App.jobs.all.first
    job.status = 'running'
    File.delete(Dineritos::App.inbox.find(token).pdf)

    get '/inbox'

    assert_includes last_response.body, %(href="/jobs/#{job.id}">Ver corrida</a>)
    assert_includes last_response.body, %(<span class="status running">#{ORBIT}corriendo</span>)
    assert_includes last_response.body, POLLS
  end

  # A retry runs on the same upload: only its newest corrida shows.
  def test_a_retried_upload_shows_only_its_last_corrida
    job_id = failed_job(classified('AMEX 2508.pdf'))
    @client.extract_error = nil
    post "/jobs/#{job_id}/retry"
    Dineritos::App.jobs.work_one

    get '/inbox'

    assert_equal 1, last_response.body.scan('terminó el').size
    refute_includes last_response.body, 'falló'
  end

  # The page is the history of the statements: the newest corrida of each one, without the guesses.
  def test_anteriores_has_the_last_corrida_of_each_statement
    %w[2507 2508].each do |period|
      process(classified("AMEX #{period}.pdf"), 'AMEX', period)
      Dineritos::App.jobs.work_one.finished_at = '2025-10-01T00:00:00Z'
    end
    again = classified('AMEX 2508.pdf')
    process(again, 'AMEX', '2508', overwrite: { again => '1' })
    Dineritos::App.jobs.work_one
    Dineritos::App.jobs.push(label: 'Sugerencias AMEX 2508') { nil }
    Dineritos::App.jobs.work_one

    get '/inbox'

    assert_equal 2, last_response.body.scan('terminó el').size
    refute_includes last_response.body, 'Sugerencias'
    refute_includes last_response.body, 'ya existe'
  end

  # The person can process a failed upload again as another statement: the first one never existed.
  def test_an_upload_corrected_to_another_statement_leaves_no_failure_behind
    token = classified('AMEX 2508.pdf')
    failed_job(token)
    @client.extract_error = nil
    process(token, 'AMEX', '2509')
    Dineritos::App.jobs.work_one

    get '/inbox'

    assert_includes last_response.body, '<b>AMEX</b> septiembre 2025'
    refute_includes last_response.body, 'falló'
  end

  # The log keeps the corridas of an account that left accounts.yaml, and it has no page.
  def test_anteriores_links_only_the_corrida_of_an_account_that_is_gone
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    job = Dineritos::App.jobs.work_one
    File.write(Dineritos::Config.accounts_file, "Otra:\n  beancount_account: Assets:Otra\n")

    get '/inbox'

    assert_equal 200, last_response.status
    assert_includes last_response.body, %(href="/jobs/#{job.id}">Ver corrida</a>)
    refute_includes last_response.body, 'href="/accounts/AMEX'
  end

  def test_a_long_history_shows_the_newest_and_the_rest_on_demand
    (1..12).to_a.product([23, 24, 25]).each do |month, year|
      Dineritos::App.jobs.push(label: format('AMEX %<year>d%<month>02d', year: year, month: month)) { nil }
      Dineritos::App.jobs.work_one
    end

    get '/inbox'
    assert_equal 25, last_response.body.scan('terminó el').size
    assert_includes last_response.body, '<a href="/inbox?todas=1">Ver las 36</a>'

    get '/inbox', todas: '1'
    assert_equal 36, last_response.body.scan('terminó el').size
  end

  def test_an_upload_whose_job_failed_comes_back_with_the_choice_and_the_job
    @client.classification = { 'account' => 'BBVA', 'period_start' => '2026-07-24', 'period_end' => '2026-08-23' }
    token = classified('estado.pdf')
    @client.extract_error = Dineritos::LLM::RateLimitError.new('rate limited', status: 429)
    process(token, 'AMEX', '2508')
    job = Dineritos::App.jobs.work_one

    get '/inbox'

    assert_includes last_response.body, '<span class="status failed">falló</span>'
    assert_includes last_response.body, %(href="/jobs/#{job.id}">Ver corrida</a>)
    assert_match(/value="AMEX"\s+selected/, last_response.body)
    assert_includes last_response.body, %(name="period[#{token}]" value="2508")
    refute_includes last_response.body, 'Procesar los listos'
  end

  def test_inbox_links_inside_the_ledger
    failed_job(classified('AMEX 2508.pdf'))
    @client.extract_error = nil
    process(classified('BBVA 2509.pdf'), 'BBVA', '2509')
    Dineritos::App.jobs.work_one
    process(classified('AMEX 2510.pdf'), 'AMEX', '2510')
    statement('BBVA', '2508')
    classified('BBVA 2508.pdf')
    classified('AMEX 2509.pdf')
    classified('estado.pdf')

    get '/inbox', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    body = last_response.body
    words = ['falló', 'ya existe', 'por confirmar', 'sin identificar', 'en cola', 'por revisar', 'Ver corrida']
    words.each { |word| assert_includes body, word }
    assert_ledger_links(body)
  end

  # Procesar and the job behind it.
  def test_processing_one_upload_runs_its_job_with_the_chosen_account
    @client.classification = { 'account' => 'BBVA', 'period_start' => '2026-07-24', 'period_end' => '2026-08-23' }
    token = classified('estado.pdf')

    process(token, 'AMEX', '2508')

    assert_equal 303, last_response.status
    job = Dineritos::App.jobs.all.first
    assert_equal ['AMEX 2508', token], [job.label, job.token]
    Dineritos::App.jobs.work_one
    assert_equal 'ok', job.status
    assert File.exist?(Dineritos::Config.statement_path('AMEX', '2508', 'beancount'))
    assert_includes File.read(Dineritos::Config.main_file), 'include'
    refute Dir.exist?(File.join(@incoming, token))
  end

  # The order is the durability property: pull before anything is written, the PDF in
  # S3 before the extraction is paid for, the push only once a statement landed.
  def test_the_job_pulls_saves_the_pdf_and_pushes_in_that_order
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')

    Dineritos::App.jobs.work_one

    assert_equal %i[pull put commit_and_push], @order
    assert_equal ['AMEX 2508'], @repo.messages
    assert_equal ['frijolero/accounts/AMEX/AMEX 2508.pdf'], @s3.calls
  end

  # The rates of the closed months ride on the commit of the statement.
  def test_the_job_updates_the_dollar_rates_before_the_push
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')

    Dineritos::DollarRates.stub(:update, -> { @order << :rates }) { Dineritos::App.jobs.work_one }

    assert_equal %i[pull put rates commit_and_push], @order
  end

  def test_a_good_job_then_saves_the_guesses_of_revisar
    File.write(File.join(@dir, 'main.beancount'), "2026-01-01 open Expenses:Food\n")
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')

    job = Dineritos::App.jobs.work_one

    assert_equal 'ok', job.status
    assert_includes job.output, 'Sugerencias guardadas: 1'
    assert_equal({ '2025-08-03 X' => %w[Expenses:Food] }, Dineritos::Suggestions.read('AMEX', '2508'))
  end

  # The statement is already pushed: a guess that fails is one line of the log.
  def test_a_failed_guess_leaves_the_job_ok
    File.write(File.join(@dir, 'main.beancount'), "2026-01-01 open Expenses:Food\n")
    @client.guess_error = Dineritos::LLM::RateLimitError.new('slow down')
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')

    job = Dineritos::App.jobs.work_one

    assert_equal 'ok', job.status
    assert_includes job.output, '✗ Sin sugerencias: slow down'
    assert_empty Dineritos::Suggestions.read('AMEX', '2508')
  end

  # A clone that cannot pull is a clone that cannot push either, so there is no point
  # paying the model for the extraction.
  def test_a_failed_pull_fails_the_job_before_the_extraction
    @repo.pull_error = 'offline'
    token = classified('AMEX 2508.pdf')
    process(token, 'AMEX', '2508')

    job = Dineritos::App.jobs.work_one

    assert_equal 'failed', job.status
    assert_includes job.error, 'offline'
    assert_empty @client.extractions
    assert Dir.exist?(File.join(@incoming, token))
  end

  # The job's pull can bring the statement after the queue: the job refuses it too.
  def test_a_failed_statement_is_never_pushed_and_keeps_the_upload
    token = classified('AMEX 2508.pdf')
    process(token, 'AMEX', '2508')
    statement('AMEX', '2508')

    job = Dineritos::App.jobs.work_one

    assert_equal 'AMEX 2508 ya existe: marca Sobrescribir', job.error
    refute_includes @order, :commit_and_push
    assert Dir.exist?(File.join(@incoming, token))
  end

  def test_processing_records_the_cutoff_day_from_the_printed_period_end
    @client.classification = { 'account' => 'AMEX', 'period_start' => '2026-07-04', 'period_end' => '2026-08-03' }
    token = classified('estado.pdf')

    process(token, 'AMEX', '2607')
    Dineritos::App.jobs.work_one

    assert_equal 3, Dineritos::Config.accounts['AMEX']['cutoff_day']
    assert_equal 31, Dineritos::Config.accounts['BBVA']['cutoff_day']
  end

  def test_processing_the_ready_ones_queues_a_job_each
    first = classified('AMEX 2508.pdf')
    second = classified('BBVA 2508.pdf')

    post '/inbox/process', tokens: "#{first} #{second}",
                           account: { first => 'AMEX', second => 'BBVA' }, period: { first => '2508', second => '2508' }

    assert_equal 303, last_response.status
    assert_equal '/inbox', URI(last_response.location).path
    assert_equal ['AMEX 2508', 'BBVA 2508'], Dineritos::App.jobs.all.map(&:label).sort
  end

  def test_one_bad_row_queues_nothing
    first = classified('AMEX 2508.pdf')
    second = classified('estado.pdf')

    post '/inbox/process', tokens: "#{first} #{second}",
                           account: { first => 'AMEX', second => '' }, period: { first => '2508', second => '' }

    assert_equal 422, last_response.status
    assert_empty Dineritos::App.jobs.all
  end

  def test_processing_rejects_a_bad_period_an_unknown_account_and_an_unknown_token
    token = classified('AMEX 2508.pdf')

    process(token, 'AMEX', '25-08')
    assert_equal 422, last_response.status
    process(token, 'HSBC', '2508')
    assert_equal 422, last_response.status
    process('a' * 16, 'AMEX', '2508')
    assert_equal 422, last_response.status
    assert_empty Dineritos::App.jobs.all
  end

  def test_processing_with_overwrite_replaces_the_statement
    statement('AMEX', '2508')
    token = classified('AMEX 2508.pdf')

    process(token, 'AMEX', '2508', overwrite: { token => '1' })
    job = Dineritos::App.jobs.work_one

    assert_equal 'ok', job.status
  end

  def test_processing_without_a_model_key_is_rejected_with_the_variable_name
    token = classified('AMEX 2508.pdf')
    Dineritos::App.client = nil

    without_env('OPENAI_API_KEY') { process(token, 'AMEX', '2508') }

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'OPENAI_API_KEY'
    assert_empty Dineritos::App.jobs.all
  end

  # The monthly cap of the owner, who pays: no new model call past it.
  def test_at_the_cap_procesar_queues_nothing
    token = classified('AMEX 2508.pdf')
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)

    process(token, 'AMEX', '2508')

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'Llegaste al límite del mes'
    assert_empty Dineritos::App.jobs.all
  end

  def test_at_the_cap_reintentar_queues_nothing
    job_id = failed_job(classified('AMEX 2508.pdf'))
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)

    post "/jobs/#{job_id}/retry"

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'Llegaste al límite del mes'
    assert_equal [job_id], Dineritos::App.jobs.all.map(&:id)
  end

  def test_at_the_cap_the_classifier_calls_no_model
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)

    classified('estado.pdf')
    get '/inbox'

    assert_empty @client.extractions
    assert_equal({ 'error' => 'Límite del mes' }, Dineritos::App.inbox.items.first.answer)
    assert_includes last_response.body, '<span class="status failed">no se clasificó</span>'
  end

  def test_at_the_cap_a_known_filename_and_solo_guardar_pdf_still_work
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)

    token = classified('AMEX 2508.pdf')
    assert_equal %w[AMEX 2508], Dineritos::App.inbox.items.first.answer.values_at('account', 'period')

    post '/inbox/backup', token: token, account: { token => 'AMEX' }, period: { token => '2508' }
    assert_equal 303, last_response.status
    assert_equal ['frijolero/accounts/AMEX/AMEX 2508.pdf'], @s3.calls
  end

  def test_at_the_cap_the_bandeja_says_so_and_offers_no_model_button
    classified('AMEX 2508.pdf')
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)
    classified('estado.pdf')

    get '/inbox'

    assert_includes last_response.body, 'Llegaste al límite del mes (3.00 de 3.00 USD). Hasta el 1 de'
    refute_includes last_response.body, '>Procesar</button>'
    refute_includes last_response.body, 'Clasificar otra vez'
  end

  def test_at_the_cap_the_job_page_offers_no_retry
    job_id = failed_job(classified('AMEX 2508.pdf'))
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)

    get "/jobs/#{job_id}"

    refute_includes last_response.body, 'Reintentar'
  end

  # The provider's own text is in English and can hold ids: the row gets the Spanish line of a
  # failed job. A bad key does not stop the Bandeja's thread.
  def test_a_model_error_of_the_classifier_shows_in_spanish
    @client.classify_error = Dineritos::LLM::AuthenticationError.new('Incorrect API key: sk-abc', status: 401)

    classified('estado.pdf')

    assert_equal({ 'error' => 'OpenAI rechazó la llave. Revisa OPENAI_API_KEY.' }, Dineritos::App.inbox.items.first.answer)
  end

  def test_a_job_queued_before_the_cap_still_runs
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)

    assert_equal 'ok', Dineritos::App.jobs.work_one.status
  end

  # Procesar without the click (App.auto_process), on the Bandeja's own worker. On TODAY,
  # BBVA (cutoff 31) last closed on July 31, so its last closed period is 2607.
  TODAY = Date.new(2026, 8, 10)

  def test_the_last_statement_on_its_cutoff_day_is_processed_without_a_click
    token = auto('estado.pdf', bbva('2026-07-01', '2026-07-31'))

    assert_equal([['BBVA 2607', token]], Dineritos::App.jobs.all.map { |job| [job.label, job.token] })
    assert_equal 'ok', Dineritos::App.jobs.work_one.status
    assert File.exist?(Dineritos::Config.statement_path('BBVA', '2607', 'beancount'))
  end

  # A bank moves a cutoff that falls on a holiday: measured, 2 of 68 statements closed the day after.
  def test_the_day_after_the_cutoff_day_still_counts
    auto('estado.pdf', bbva('2026-07-02', '2026-08-01'))

    assert_equal ['BBVA 2607'], Dineritos::App.jobs.all.map(&:label)
  end

  # Never the day before: a statement that closes on the 31st, read as an account that closes
  # on the 1st, would pass.
  def test_the_day_before_the_cutoff_day_waits
    token = auto('estado.pdf', bbva('2026-06-30', '2026-07-30'))

    assert_empty Dineritos::App.jobs.all
    assert_equal 'cerró el 2026-07-30 y su corte es el día 31', waits(token)
  end

  def test_an_older_statement_waits_and_says_why
    auto('estado.pdf', bbva('2026-06-01', '2026-06-30'))

    get '/inbox'

    assert_empty Dineritos::App.jobs.all
    assert_includes last_response.body, '<span class="status missing">por confirmar</span>'
    assert_includes last_response.body, 'No se procesó solo: el último periodo cerrado es 2607.'
  end

  # The first click records the cutoff day; from then on the account can go on its own.
  def test_an_account_without_a_cutoff_day_waits
    token = auto('estado.pdf', { 'account' => 'AMEX', 'period_start' => '2026-07-04', 'period_end' => '2026-08-03' })

    assert_empty Dineritos::App.jobs.all
    assert_equal 'la cuenta aún no tiene día de corte', waits(token)
  end

  # The person named the file: no date check, but nothing else changes.
  def test_a_file_named_after_its_statement_is_processed_without_a_click
    auto('AMEX 2508.pdf')

    assert_equal ['AMEX 2508'], Dineritos::App.jobs.all.map(&:label)
  end

  def test_an_existing_statement_waits_for_sobrescribir
    statement('AMEX', '2508')
    auto('AMEX 2508.pdf')

    assert_empty Dineritos::App.jobs.all
  end

  # The first upload is in a corrida: the second waits as a repeat of it.
  def test_a_statement_already_in_a_corrida_waits
    auto('AMEX 2508.pdf')
    token = auto('AMEX 2508.pdf')

    assert_equal ['AMEX 2508'], Dineritos::App.jobs.all.map(&:label)
    assert_equal :busy, Dineritos::App.inbox.rows(Dineritos::App.jobs.all).find { |row| row.item.token == token }.status
  end

  def test_at_the_cap_a_named_file_waits
    spend(Dineritos::Usage::DEFAULT_CAP_MICROS)
    token = auto('AMEX 2508.pdf')

    assert_empty Dineritos::App.jobs.all
    assert_equal 'llegaste al límite del mes', waits(token)
  end

  # The step runs on the Bandeja's thread: a failure becomes the reason, and the thread goes on.
  def test_a_failure_of_the_automatic_step_leaves_the_upload_waiting
    token = Dineritos::App.jobs.stub(:push, ->(**) { raise 'sin cola' }) { auto('AMEX 2508.pdf') }

    assert_equal 'sin cola', waits(token)
  end

  def test_procesar_after_a_wait_drops_the_reason
    token = auto('estado.pdf', bbva('2026-06-01', '2026-06-30'))

    process(token, 'BBVA', '2606')

    assert_nil Dineritos::App.inbox.find(token).answer['waits']
  end

  # Solo guardar PDF and Descartar.
  def test_saving_only_the_pdf_puts_it_in_s3_without_a_job
    token = classified('estado.pdf')

    post '/inbox/backup', token: token, account: { token => 'AMEX' }, period: { token => '2508' }

    assert_equal 303, last_response.status
    assert_equal '/inbox', URI(last_response.location).path
    assert_equal ['frijolero/accounts/AMEX/AMEX 2508.pdf'], @s3.calls
    assert_equal [:put], @order
    assert_empty Dineritos::App.inbox.items
    assert_empty Dineritos::App.jobs.all
  end

  def test_saving_only_the_pdf_keeps_the_upload_when_s3_fails
    token = classified('AMEX 2508.pdf')
    @s3.put_error = 'boom'

    post '/inbox/backup', token: token, account: { token => 'AMEX' }, period: { token => '2508' }

    assert_equal 502, last_response.status
    assert_includes last_response.body, 'boom'
    assert_equal [token], Dineritos::App.inbox.items.map(&:token)
  end

  def test_saving_only_the_pdf_of_an_existing_statement_needs_sobrescribir
    statement('AMEX', '2508')
    token = classified('AMEX 2508.pdf')
    fields = { token: token, account: { token => 'AMEX' }, period: { token => '2508' } }

    post '/inbox/backup', fields
    assert_equal 422, last_response.status
    assert_empty @s3.calls

    post '/inbox/backup', fields.merge(overwrite: { token => '1' })
    assert_equal 303, last_response.status
    assert_equal ['frijolero/accounts/AMEX/AMEX 2508.pdf'], @s3.calls
  end

  def test_saving_only_the_pdf_says_where_it_went
    token = classified('estado.pdf')

    post '/inbox/backup', token: token, account: { token => 'AMEX' }, period: { token => '2508' }
    follow_redirect!

    assert_includes last_response.body, '<p class="notice">El PDF de <a href="/accounts/AMEX">AMEX agosto 2025</a> ' \
                                        'quedó guardado, sin procesar.</p>'
  end

  def test_saving_only_the_pdf_rejects_an_unknown_account
    token = classified('AMEX 2508.pdf')

    post '/inbox/backup', token: token, account: { token => 'HSBC' }, period: { token => '2508' }

    assert_equal 422, last_response.status
    assert_empty @s3.calls
  end

  def test_discard_deletes_the_upload
    token = classified('AMEX 2508.pdf')

    post '/inbox/discard', token: token

    assert_equal 303, last_response.status
    assert_equal '/inbox', URI(last_response.location).path
    assert_empty Dineritos::App.inbox.items
    assert_empty @s3.calls
  end

  def test_discard_says_what_it_discarded
    post '/inbox/discard', token: classified('estado.pdf')
    follow_redirect!

    assert_includes last_response.body, '<p class="notice">Descartaste estado.pdf.</p>'
  end

  def test_discard_of_an_unknown_token_is_rejected
    post '/inbox/discard', token: '../incoming'

    assert_equal 422, last_response.status
  end

  # The job pages.
  def test_job_page_polls_while_running_and_links_when_done
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    job_id = Dineritos::App.jobs.all.first.id

    get "/jobs/#{job_id}"
    assert_includes last_response.body, POLLS

    Dineritos::App.jobs.work_one
    get "/jobs/#{job_id}"
    refute_includes last_response.body, 'name="poll"'
    assert_includes last_response.body, '/accounts/AMEX/2508'
  end

  def test_job_page_names_the_month
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')

    get "/jobs/#{Dineritos::App.jobs.all.first.id}"

    assert_includes last_response.body, '<title>AMEX agosto 2025</title>'
    assert_includes last_response.body, '<h1>AMEX agosto 2025</h1>'
  end

  def test_job_page_shows_the_error_for_a_failed_job
    process(classified('AMEX 2508.pdf'), 'AMEX', '2508')
    statement('AMEX', '2508')
    job = Dineritos::App.jobs.work_one

    get "/jobs/#{job.id}"

    assert_includes last_response.body, '<p class="error" role="alert">AMEX 2508 ya existe: marca Sobrescribir</p>'
  end

  # A 429 fails the job at extraction, before the local PDF is deleted, so the upload can run again.
  def test_a_failed_extraction_offers_a_retry_that_queues_the_same_upload
    token = classified('AMEX 2508.pdf')
    job_id = failed_job(token)

    get "/jobs/#{job_id}"
    assert_includes last_response.body, 'Reintentar'

    @client.extract_error = nil
    post "/jobs/#{job_id}/retry"
    retry_job = Dineritos::App.jobs.find(last_response.location[%r{/jobs/(.+)\z}, 1])
    Dineritos::App.jobs.work_one

    assert_equal ['AMEX 2508', token, 'ok'], [retry_job.label, retry_job.token, retry_job.status]
  end

  # A first statement needs its cutoff day, also when its first try failed.
  def test_a_retry_records_the_cutoff_day_too
    @client.classification = { 'account' => 'AMEX', 'period_start' => '2026-07-04', 'period_end' => '2026-08-03' }
    job_id = failed_job(classified('estado.pdf'), '2607')
    @client.extract_error = nil

    post "/jobs/#{job_id}/retry"
    Dineritos::App.jobs.work_one

    assert_equal 3, Dineritos::Config.accounts['AMEX']['cutoff_day']
  end

  def test_no_retry_once_that_statement_exists
    job_id = failed_job(classified('AMEX 2508.pdf'))
    statement('AMEX', '2508')

    get "/jobs/#{job_id}"
    refute_includes last_response.body, 'Reintentar'

    post "/jobs/#{job_id}/retry"
    assert_equal 422, last_response.status
  end

  # Reintentar in the Bandeja queued the upload again: the button of the job page goes, and a
  # stale one is refused on the job page.
  def test_no_retry_while_that_statement_is_in_a_corrida
    token = classified('AMEX 2508.pdf')
    job_id = failed_job(token)
    post '/inbox/process', tokens: token

    get "/jobs/#{job_id}"
    refute_includes last_response.body, 'Reintentar'

    post "/jobs/#{job_id}/retry"
    assert_equal 422, last_response.status
    assert_includes last_response.body, 'Esta corrida ya no se puede reintentar: mira Subidas.'
    assert_equal 2, Dineritos::App.jobs.all.size
  end

  def test_no_retry_without_a_model_key
    job_id = failed_job(classified('AMEX 2508.pdf'))
    Dineritos::App.client = nil

    get "/jobs/#{job_id}"
    refute_includes last_response.body, 'Reintentar'

    without_env('OPENAI_API_KEY') { post "/jobs/#{job_id}/retry" }
    assert_equal 422, last_response.status
    assert_includes last_response.body, 'OPENAI_API_KEY'
  end

  def test_no_retry_without_the_uploaded_pdf
    token = classified('AMEX 2508.pdf')
    job_id = failed_job(token)
    FileUtils.rm_rf(File.join(@incoming, token))

    get "/jobs/#{job_id}"

    refute_includes last_response.body, 'Reintentar'
  end

  def test_job_pages_link_inside_the_ledger
    failed = failed_job(classified('AMEX 2508.pdf'))
    @client.extract_error = nil
    process(classified('BBVA 2508.pdf'), 'BBVA', '2508')
    ok = Dineritos::App.jobs.work_one.id

    pages = { '/inbox' => '<b>AMEX</b> agosto 2025', "/jobs/#{failed}" => 'Reintentar',
              "/jobs/#{ok}" => 'Ver estado de cuenta' }
    pages.each do |path, text|
      get path, {}, 'SCRIPT_NAME' => LEDGER_ROOT

      assert_includes last_response.body, text, path
      assert_ledger_links(last_response.body)
    end
  end

  def test_job_page_404s_for_an_unknown_id
    get '/jobs/nope'

    assert_equal 404, last_response.status
  end

  def test_pdf_download_redirects_to_s3_presigned_url
    get '/accounts/AMEX/2508/pdf'

    assert_equal 302, last_response.status
    assert_equal 'https://s3.example/frijolero/accounts/AMEX/AMEX%202508.pdf?sig=1', last_response.headers['Location']
    assert_equal ['frijolero/accounts/AMEX/AMEX 2508.pdf'], Dineritos::App.s3.calls
  end

  def test_pdf_download_with_account_containing_space
    # Add BBVA TDC to accounts
    accounts_file = File.join(@dir, 'config', 'accounts.yaml')
    File.write(accounts_file, <<~YAML)
      AMEX:
        beancount_account: "Liabilities:Amex"
      BBVA TDC:
        beancount_account: "Assets:BBVA"
    YAML

    get '/accounts/BBVA%20TDC/2508/pdf'

    assert_equal 302, last_response.status
    assert_equal 'https://s3.example/frijolero/accounts/BBVA%20TDC/BBVA%20TDC%202508.pdf?sig=1',
                 last_response.headers['Location']
    assert_equal ['frijolero/accounts/BBVA TDC/BBVA TDC 2508.pdf'], Dineritos::App.s3.calls
  end

  def test_pdf_download_returns_404_for_unknown_account
    get '/accounts/UNKNOWN/2508/pdf'

    assert_equal 404, last_response.status
    assert_empty Dineritos::App.s3.calls
  end

  def test_pdf_download_returns_404_for_invalid_period
    get '/accounts/AMEX/25-08/pdf'

    assert_equal 404, last_response.status
    assert_empty Dineritos::App.s3.calls
  end

  private

  # A POST to /api/upload as Login passes it on for an `upload` token.
  def api_post(params, env = {}) = post('/api/upload', params, { 'dineritos.api_scope' => 'upload' }.merge(env))

  # The token of a new upload through the API, before the classifier.
  def api_upload(filename)
    before = Dineritos::App.inbox.items.map(&:token)
    api_post pdf: pdf_upload(filename)
    (Dineritos::App.inbox.items.map(&:token) - before).first
  end

  # A file named after its statement has its answer at the upload; any other waits for the worker.
  def classified(filename)
    api_upload(filename).tap { |token| @worker.work_one unless Dineritos::App.inbox.find(token).answer }
  end

  def process(token, account, period, **)
    post '/inbox/process', tokens: token, account: { token => account }, period: { token => period }, **
  end

  # The token of a new upload that went through the Bandeja's own worker on TODAY: the request
  # answers a named file, and the worker's thread any other.
  def auto(filename, classification = nil)
    @client.classification = classification if classification
    worker = Dineritos::App.inbox_worker = Dineritos::App.new_inbox_worker(Dineritos::Ledger.current)
    Date.stub(:today, TODAY) do
      api_upload(filename).tap { |token| worker.work_one unless Dineritos::App.inbox.find(token).answer }
    end
  end

  def bbva(from, to) = { 'account' => 'BBVA', 'period_start' => from, 'period_end' => to }

  def waits(token) = Dineritos::App.inbox.find(token).answer['waits']

  # The id of a job that failed at extraction with a rate limit.
  def failed_job(token, period = '2508')
    @client.extract_error = Dineritos::LLM::RateLimitError.new('rate limited', status: 429)
    process(token, 'AMEX', period)
    Dineritos::App.jobs.work_one.id
  end

  # A model call of the owner of the ledger, this month.
  def spend(micros)
    Dineritos::DB.insert('INSERT INTO usage (user_id, ledger_id, prompt, model, input_tokens, output_tokens, ' \
                         "cost_micros, at) VALUES (?, 'test', 'default', 'gpt-6-sol', 0, 0, ?, ?)",
                         Dineritos::Ledger.current.owner_id, micros, Time.now.utc.iso8601)
  end

  # The main file with the accounts of a card payment, and `entries`.
  def transfers_ledger(entries)
    File.write(File.join(@dir, 'main.beancount'), <<~BEANCOUNT + entries)
      2026-01-01 open Assets:BBVA
      2026-01-01 open Liabilities:Amex
      2026-01-01 open Assets:Transfers
    BEANCOUNT
  end

  def statement(account, period)
    path = Dineritos::Config.statement_path(account, period, 'beancount')
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, '')
  end

  # Each fake PDF has bytes of its own: the Bandeja copies the answer of an upload with the same bytes.
  def pdf_upload(filename, name: nil)
    path = File.join(@dir, "upload-#{rand(1_000_000)}-#{filename}")
    File.write(path, "%PDF-1.4\n%#{File.basename(path)}\n")
    Rack::Test::UploadedFile.new(path, 'application/pdf', original_filename: name || filename)
  end
end
