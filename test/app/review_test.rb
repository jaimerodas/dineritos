# frozen_string_literal: true

require 'test_helper'
require 'rack/test'
require 'digest'
require 'fileutils'

class ReviewTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  # Lines 1, 5, 15 and 19 are unclassified; line 10 is classified and never in the form.
  STATEMENT = <<~BEAN
    2026-10-04 * "PORTAL TELCEL CLARO MEXICO RFCRDI841003QJ4 /REFE580559D7FA1"
      Liabilities:Amex  -499.00 MXN
      Expenses:FIXME

    2026-10-05 * "Amazon" ""
      source_desc: "AMAZON MX*AMAZON RETAIL MEXICO CITY RFCANE140618P37 /REF3Gj2"
      Liabilities:Amex  -205.50 MXN
      Expenses:FIXME

    2026-10-06 * "Uber" "Uber Eats"
      source_desc: "UBER EATS HTTPS://HELP.UB"
      Liabilities:Amex  -100.00 MXN
      Expenses:Food:Delivery

    2026-10-10 * "UNITED AIRLINES HOUSTON Dólar U.S.A. 169.00"
      Liabilities:Amex  -3,150.00 MXN
      Expenses:FIXME

    2026-10-17 * "UNITED AIRLINES HOUSTON Dólar U.S.A. 229.80"
      Liabilities:Amex  -4,200.00 MXN
      Expenses:FIXME
  BEAN

  RULES = <<~YAML
    # Las reglas de AMEX
    start_with:
      AMAZON:
        payee: Amazon
        narration: ''
    include: {}
  YAML

  class Checker
    attr_accessor :errors
    attr_reader :checks

    def check
      @checks = @checks.to_i + 1
      errors.respond_to?(:call) ? errors.call : errors.to_a
    end
  end

  class Repo
    attr_reader :messages
    attr_accessor :failure

    def initialize
      @messages = []
    end

    def commit_and_push(message)
      @messages << message
      raise Dineritos::LedgerRepo::Error, failure if failure
    end
  end

  def setup
    @dir = enter_test_ledger
    File.write(File.join(@dir, 'config', 'accounts.yaml'), <<~YAML)
      AMEX:
        beancount_account: "Liabilities:Amex"
      CETES:
        beancount_account: "Assets:CETES"
        converter_type: cetes_directo
    YAML
    File.write(File.join(@dir, 'main.beancount'), %w[Liabilities:Amex Expenses:Food:Delivery Expenses:Utilities:Phone
                                                     Expenses:Travel:Flights Expenses:Home:Supplies Expenses:FIXME]
                                                    .map { |a| "2026-01-01 open #{a}\n" }.join)
    @path = Dineritos::Config.statement_path('AMEX', '2610', 'beancount')
    FileUtils.mkdir_p(File.dirname(@path))
    File.write(@path, STATEMENT)
    FileUtils.mkdir_p(File.join(@dir, 'config', 'rules'))
    @rules = Dineritos::Config.rules_path('AMEX')
    File.write(@rules, RULES)
    Dineritos::App.repo = @repo = Repo.new
    Dineritos::App.reports = @checker = Checker.new
    Dineritos::App.jobs = Dineritos::Jobs.new(log_path: File.join(@dir, 'jobs.jsonl'))
  end

  def teardown
    leave_test_ledger
    Dineritos::App.repo = nil
    Dineritos::App.reports = nil
    Dineritos::App.jobs = nil
    Dineritos::App.client = nil
  end

  # The model of "Sugerir cuentas": it answers the first row of the list.
  class Client
    def ask(_text, _spec) = { 'rows' => [{ 'row' => 1, 'accounts' => %w[Expenses:Utilities:Phone] }] }
  end

  TELCEL = '2026-10-04 PORTAL TELCEL CLARO MEXICO RFCRDI841003QJ4 /REFE580559D7FA1'

  def guesses(map)
    path = Dineritos::Suggestions.path('AMEX', '2610')
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(map))
  end

  def app
    Dineritos::App
  end

  def save(choice, digest = Digest::SHA256.hexdigest(File.read(@path)))
    post '/accounts/AMEX/2610/review', digest: digest, choice: choice
  end

  def test_review_lists_the_unclassified_rows_as_one_form
    get '/accounts/AMEX/2610/review'

    assert_equal 200, last_response.status
    body = last_response.body
    assert_includes body, '<form method="post" action="/accounts/AMEX/2610/review" class="review" '
    assert_includes body, %(name="digest" value="#{Digest::SHA256.hexdigest(STATEMENT)}")
    assert_equal %w[1 5 15 19], body.scan(/name="choice\[(\d+)\]\[account\]"/).flatten
    refute_includes body, 'UBER EATS'
    assert_includes body, '<option value="Expenses:Travel:Flights">'
    # The account's payee stays, and a rule starts as the description up to the RFC or the dollars.
    assert_includes body, 'name="choice[5][payee]" value="Amazon"'
    assert_includes body, 'name="choice[1][pattern]" value="PORTAL TELCEL CLARO MEXICO"'
    assert_includes body, 'name="choice[15][pattern]" value="UNITED AIRLINES HOUSTON"'
  end

  # The invoice of the Amazon row: the invented 'ingreso', with the day and the amount of the charge.
  def amazon_invoice
    store_cfdi('ingreso', 'Fecha="2025-03-10' => 'Fecha="2026-10-04', 'Total="1044.00"' => 'Total="205.50"')
  end

  INVOICE = 'aaaaaaaa-0000-4000-8000-000000000001'

  def test_a_row_shows_the_invoice_that_it_paid_and_starts_with_its_narration
    amazon_invoice

    get '/accounts/AMEX/2610/review', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_includes last_response.body,
                    '<input type="checkbox" name="choice[5][cfdi]" value="1" checked> Factura</label>'
    link = %(<a href="#{LEDGER_ROOT}/facturas/#{INVOICE}">TIENDA DE EJEMPLO &amp; HIJOS</a>)
    assert_includes last_response.body, "#{link}: Jabón de manos, 500 ml; Papel, 12 rollos"
    assert_includes last_response.body, 'name="choice[5][narration]" value="Jabón de manos, 500 ml y 1 más"'
    assert_equal 1, last_response.body.scan('[cfdi]').size, 'only the row of that amount'
    assert_ledger_links(last_response.body)
  end

  def test_saving_a_row_with_its_invoice_links_it_in_the_ledger
    amazon_invoice

    save('5' => { 'account' => 'Expenses:Home:Supplies', 'narration' => 'Jabón', 'cfdi' => '1' })

    assert_includes File.read(@path), <<~BEAN
      2026-10-05 * "Amazon" "Jabón"
        cfdi: "#{INVOICE}"
        source_desc: "AMAZON MX*AMAZON RETAIL MEXICO CITY RFCANE140618P37 /REF3Gj2"
        Liabilities:Amex  -205.50 MXN
        Expenses:Home:Supplies
    BEAN
    assert_includes last_response.headers['Location'], 'linked=1'
    File.write(File.join(@dir, 'main.beancount'), %(include "accounts/AMEX/AMEX 2610.beancount"\n), mode: 'a')
    assert_equal([{ file: 'accounts/AMEX/AMEX 2610.beancount', line: 5, date: '2026-10-05', text: 'Amazon: Jabón' }],
                 Dineritos::CfdiLinks.all[INVOICE])

    get '/accounts/AMEX/2610/review'

    refute_includes last_response.body, '[cfdi]', 'a linked document is offered to no other row'
  end

  def test_the_notice_counts_the_rows_with_their_invoice
    get '/accounts/AMEX/2610/review?classified=2&linked=1'

    assert_includes last_response.body, '2 clasificadas, 1 con su factura'
  end

  # Its invoice came after the guesses of the statement, so the row has none.
  def test_sugerir_cuentas_comes_back_for_a_row_whose_invoice_has_no_guess
    Dineritos::App.client = Object.new
    File.write(Dineritos::Suggestions.path('AMEX', '2610').tap { |path| FileUtils.mkdir_p(File.dirname(path)) }, '{}')
    get '/accounts/AMEX/2610/review'

    refute_includes last_response.body, 'Sugerir cuentas'

    amazon_invoice
    get '/accounts/AMEX/2610/review'

    assert_includes last_response.body, 'Sugerir cuentas'
  ensure
    Dineritos::App.client = nil
  end

  # The server writes the document that it matched: the form only ticks the box.
  def test_the_form_cannot_name_another_document_or_link_a_row_without_one
    amazon_invoice

    save('5' => { 'account' => 'Expenses:Home:Supplies', 'cfdi' => 'bbbbbbbb-0000-4000-8000-000000000099' },
         '1' => { 'account' => 'Expenses:Utilities:Phone', 'cfdi' => INVOICE })

    assert_equal [%(  cfdi: "#{INVOICE}"\n)], File.readlines(@path).grep(/cfdi/)
    assert_includes File.read(@path), %(  cfdi: "#{INVOICE}"\n  source_desc: "AMAZON)
  end

  def test_a_row_whose_box_is_not_ticked_keeps_no_link
    amazon_invoice

    save('5' => { 'account' => 'Expenses:Home:Supplies' })

    refute_includes File.read(@path), 'cfdi'
    refute_includes last_response.headers['Location'], 'linked'
  end

  def test_each_payee_field_offers_the_payees_of_the_ledger
    File.write(File.join(@dir, 'main.beancount'), %(include "accounts/AMEX/*.beancount"\n), mode: 'a')
    get '/accounts/AMEX/2610/review'

    body = last_response.body
    assert_includes body, '<datalist id="review-payees"><option value="Amazon"><option value="Uber"></datalist>'
    assert_equal 4, body.scan(/name="choice\[\d+\]\[payee\]"[^>]* list="review-payees"/).size
  end

  def test_the_revisar_button_carries_the_count
    get '/accounts/AMEX/2610'

    assert_includes last_response.body,
                    '<a class="button primary" href="/accounts/AMEX/2610/review" ' \
                    'aria-label="Revisar, 4 sin clasificar">Revisar<span class="tally">4</span></a>'
  end

  def test_saving_applies_each_row_and_commits_once
    save('1' => { account: 'Expenses:Utilities:Phone', payee: 'Telcel' },
         '5' => { account: 'Expenses:Home:Supplies', payee: 'Amazon', narration: 'Pilas  CR2032' },
         '15' => { account: '', payee: '', narration: '' })

    assert_equal 303, last_response.status
    assert_equal 'http://example.org/accounts/AMEX/2610/review?classified=2', last_response.location
    text = File.read(@path)
    assert_includes text, <<~BEAN
      2026-10-04 * "Telcel" "PORTAL TELCEL CLARO MEXICO RFCRDI841003QJ4 /REFE580559D7FA1"
        Liabilities:Amex  -499.00 MXN
        Expenses:Utilities:Phone
    BEAN
    assert_includes text, <<~BEAN
      2026-10-05 * "Amazon" "Pilas CR2032"
        source_desc: "AMAZON MX*AMAZON RETAIL MEXICO CITY RFCANE140618P37 /REF3Gj2"
        Liabilities:Amex  -205.50 MXN
        Expenses:Home:Supplies
    BEAN
    assert_includes text, STATEMENT.lines[9..].join # Uber and both United rows, untouched
    assert_equal ['Revisión AMEX 2610'], @repo.messages
    assert_equal 2, @checker.checks
    assert_equal RULES, File.read(@rules)
  end

  def test_a_rule_from_one_row_classifies_the_rows_like_it_in_the_same_save
    save('15' => { account: 'Expenses:Travel:Flights', payee: 'United', rule: '1',
                   pattern: 'UNITED AIRLINES HOUSTON' })

    assert_equal 'http://example.org/accounts/AMEX/2610/review?classified=2&new_rules=1', last_response.location
    text = File.read(@path)
    assert_equal 2, text.scan(%(* "United" "UNITED AIRLINES HOUSTON)).size
    assert_equal 2, text.scan('Expenses:Travel:Flights').size
    assert_equal <<~YAML, File.read(@rules)
      # Las reglas de AMEX
      start_with:
        AMAZON:
          payee: Amazon
          narration: ''
        UNITED AIRLINES HOUSTON:
          payee: United
          account: Expenses:Travel:Flights
      include: {}
    YAML
    assert_equal ['Revisión AMEX 2610'], @repo.messages
  end

  # The row gets what its rule gives to the next one: the date, not the code.
  def test_a_rule_with_a_date_code_keeps_the_code_and_the_row_gets_its_date
    save('15' => { account: 'Expenses:Travel:Flights', narration: 'Vuelo %B %Y', rule: '1',
                   pattern: 'UNITED AIRLINES HOUSTON' })

    assert_equal 2, File.read(@path).scan('* "Vuelo Octubre 2026"').size
    assert_includes File.read(@rules), "    narration: Vuelo %B %Y\n"
  end

  def test_a_row_without_regla_keeps_the_narration_as_typed
    save('15' => { account: 'Expenses:Travel:Flights', narration: 'Vuelo %B %Y' })

    assert_includes File.read(@path), '* "Vuelo %B %Y"'
  end

  def test_an_unknown_account_is_422_keeps_what_was_typed_and_writes_nothing
    save('1' => { account: 'Expenses:Telefono' }, '5' => { account: 'Expenses:Home:Supplies' })

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'name="choice[1][account]" value="Expenses:Telefono"'
    assert_includes last_response.body, '<span class="status failed">No existe la categoría Expenses:Telefono</span>'
    assert_equal STATEMENT, File.read(@path)
    assert_empty @repo.messages
  end

  MAIN = 'main.beancount'

  def main = File.read(File.join(@dir, MAIN))

  def test_a_missing_account_offers_to_open_it_on_its_row_only
    save('1' => { account: 'Expenses:Telefono' }, '5' => { account: 'Expenses:Home:Supplies' })

    assert_equal 1, last_response.body.scan('y guardar</button>').size
    assert_includes last_response.body,
                    '<button type="submit" name="open[]" value="Expenses:Telefono" data-busy="Creando…">'
  end

  def chosen(line) = last_response.body[/name="choice\[#{line}\]\[account\]" value="([^"]*)"/, 1]

  # The names of a category that a person types. The page that comes back has the full ones.
  def test_a_category_needs_no_full_name
    save('1' => { account: 'phone' }, '5' => { account: 'home supplies' },
         '15' => { account: 'amex', parts: [{ account: 'flights', amount: '50' }] })

    assert_equal 422, last_response.status
    assert_includes last_response.body, '«amex» puede ser Liabilities:Amex.'
    assert_equal(%w[Expenses:Utilities:Phone Expenses:Home:Supplies amex], [1, 5, 15].map { |line| chosen(line) })
    assert_equal STATEMENT, File.read(@path)

    save('1' => { account: 'phone' }, '15' => { account: 'delivery', parts: [{ account: 'flights', amount: '50' }] })

    assert_equal 303, last_response.status
    saved = File.read(@path)
    %w[Utilities:Phone Food:Delivery Travel:Flights].each { |name| assert_includes saved, "  Expenses:#{name}" }
  end

  def test_a_new_word_offers_to_create_its_category
    save('1' => { account: 'veterinario' })

    assert_equal 422, last_response.status
    assert_equal 'Expenses:Veterinario', chosen(1)
    assert_includes last_response.body, 'No existe la categoría Expenses:Veterinario'
    assert_includes last_response.body, '>Crear Expenses:Veterinario y guardar</button>'
  end

  # Through rledger: a category that a newer statement opened takes a movement of an older one.
  def test_a_category_opened_in_revisar_takes_a_movement_of_an_older_statement
    Dineritos::App.reports = nil
    File.write(@path, %(2026-10-04 * "TELCEL"\n  Liabilities:Amex  -100.00 MXN\n  Expenses:FIXME\n))
    older = Dineritos::Config.statement_path('AMEX', '2609', 'beancount')
    File.write(older, File.read(@path).sub('2026-10', '2026-09'))
    main_file = File.join(@dir, 'main.beancount')
    [older, @path].each { |path| File.write(main_file, %(include "#{path.delete_prefix("#{@dir}/")}"\n), mode: 'a') }

    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(File.read(@path)), open: 'Expenses:Telefono',
                                       choice: { '1' => { account: 'Expenses:Telefono' } }
    assert_equal 303, last_response.status, last_response.body
    post '/accounts/AMEX/2609/review', digest: Digest::SHA256.hexdigest(File.read(older)),
                                       choice: { '1' => { account: 'Expenses:Telefono' } }
    assert_equal 303, last_response.status, last_response.body[/class="status failed">[^<]*/]
  end

  # One save: the `open` line, the rows, one commit.
  def test_abrir_la_cuenta_opens_it_and_saves_the_rows_in_one_commit
    opens = main
    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(STATEMENT), open: 'Expenses:Travel:Air',
                                       choice: { '19' => { account: 'Expenses:Travel:Air' },
                                                 '15' => { account: 'Expenses:Travel:Air' },
                                                 '5' => { account: 'Expenses:Home:Supplies' } }

    assert_equal 303, last_response.status
    assert_equal "#{opens}2000-01-01 open Expenses:Travel:Air\n", main
    assert_equal 2, File.read(@path).scan("  Expenses:Travel:Air\n").size
    assert_includes File.read(@path), "  Expenses:Home:Supplies\n"
    assert_equal ['Revisión AMEX 2610'], @repo.messages
    follow_redirect!
    assert_includes last_response.body, '3 clasificadas, cuenta nueva Expenses:Travel:Air'
  end

  def test_the_open_line_goes_to_the_file_of_the_opens_when_the_ledger_has_one
    opens = File.join(@dir, 'account_opens.beancount')
    File.write(opens, "2026-01-01 open Assets:Other\n")
    before = main
    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(STATEMENT), open: 'Expenses:Telefono',
                                       choice: { '1' => { account: 'Expenses:Telefono' } }

    assert_equal "2026-01-01 open Assets:Other\n2000-01-01 open Expenses:Telefono\n", File.read(opens)
    assert_equal before, main
  end

  def test_a_save_that_fails_the_check_takes_the_open_line_back
    before = main
    @checker.errors = lambda {
      File.read(@path).include?('Telefono') ? [{ code: 'E9', message: 'nope', file: 'x', line: 1 }] : []
    }
    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(STATEMENT), open: 'Expenses:Telefono',
                                       choice: { '1' => { account: 'Expenses:Telefono' } }

    assert_equal 422, last_response.status
    assert_equal before, main
    assert_equal STATEMENT, File.read(@path)
    assert_empty @repo.messages
  end

  # Two rows, each on a new account: the first click cannot save, because the other account is
  # still missing. The page keeps that account as one to open, so the second click opens both.
  def test_two_new_accounts_take_two_clicks_and_the_second_saves_both
    choice = { '1' => { account: 'Expenses:Telefono' }, '5' => { account: 'Expenses:Otra' } }
    before = main
    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(STATEMENT), open: ['Expenses:Telefono'],
                                       choice: choice

    assert_equal 422, last_response.status
    body = last_response.body
    assert_equal ['Expenses:Otra'], body.scan(/<button type="submit" name="open\[\]" value="([^"]+)"/).flatten
    assert_includes body, '<input type="hidden" name="open[]" value="Expenses:Telefono">'
    assert_includes body, '<span class="status pending">Expenses:Telefono se crea al guardar</span>'
    assert_equal 1, body.scan('se crea al guardar').size
    assert_equal before, main

    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(STATEMENT),
                                       open: ['Expenses:Telefono', 'Expenses:Otra'], choice: choice

    assert_equal 303, last_response.status
    assert_equal "#{before}2000-01-01 open Expenses:Telefono\n2000-01-01 open Expenses:Otra\n", main
    assert_includes File.read(@path), "  Expenses:Telefono\n"
    assert_includes File.read(@path), "  Expenses:Otra\n"
    assert_equal ['Revisión AMEX 2610'], @repo.messages
    follow_redirect!
    assert_includes last_response.body, '2 clasificadas, cuentas nuevas Expenses:Telefono, Expenses:Otra'
  end

  def test_abrir_does_nothing_for_an_account_that_no_row_uses_or_a_name_that_beancount_refuses
    before = main
    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(STATEMENT), open: 'Expenses:Nadie',
                                       choice: { '1' => { account: 'Expenses:Utilities:Phone' } }

    assert_equal 303, last_response.status
    assert_equal before, main

    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(File.read(@path)), open: 'expenses:casa',
                                       choice: { '5' => { account: 'expenses:casa' } }

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'No existe la cuenta expenses:casa'
    refute_includes last_response.body, 'y guardar</button>'
    assert_equal before, main
  end

  def test_a_closed_account_says_when_it_closed_and_cannot_be_opened
    File.write(File.join(@dir, MAIN), "#{main}2026-01-01 open Expenses:Vieja\n2026-06-30 close Expenses:Vieja\n")
    before = main
    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(STATEMENT), open: 'Expenses:Vieja',
                                       choice: { '1' => { account: 'Expenses:Vieja' } }

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'La categoría Expenses:Vieja se cerró el 2026-06-30'
    refute_includes last_response.body, 'y guardar</button>'
    assert_equal before, main
  end

  # Dividir: the row keeps the rest, and each part is a posting under it with its amount.
  def test_each_row_can_be_divided
    get '/accounts/AMEX/2610/review'

    assert_equal 4, last_response.body.scan('<button type="button" class="divide">Dividir</button>').size
    assert_includes last_response.body, '<template><div class="fields part">'
    assert_includes last_response.body, 'name="choice[5][parts][][account]" value=""'
    assert_includes last_response.body, 'name="choice[5][parts][][amount]" value=""'
  end

  def test_a_part_goes_under_the_row_with_its_amount_and_the_row_keeps_the_rest
    save('1' => { account: 'Expenses:Utilities:Phone', narration: 'Plan',
                  parts: [{ account: 'Expenses:Home:Supplies', amount: '99' }, { account: '', amount: '' }] })

    assert_equal 303, last_response.status
    assert_equal <<~BEAN, File.read(@path).lines[0..4].join
      2026-10-04 * "Plan"
        source_desc: "PORTAL TELCEL CLARO MEXICO RFCRDI841003QJ4 /REFE580559D7FA1"
        Liabilities:Amex  -499.00 MXN
        Expenses:Utilities:Phone  400.00 MXN
        Expenses:Home:Supplies  99.00 MXN
    BEAN
    assert_equal ['Revisión AMEX 2610'], @repo.messages
    follow_redirect!
    assert_includes last_response.body, '1 clasificada, 1 dividida'
  end

  # A part with no Cuenta on the row: the part is classified, and the rest waits in Revisar.
  def test_a_part_alone_leaves_the_rest_of_the_row_to_review
    save('1' => { account: '', parts: [{ account: 'Expenses:Home:Supplies', amount: '99.50' }] })

    assert_equal ["  Expenses:FIXME  399.50 MXN\n", "  Expenses:Home:Supplies  99.50 MXN\n"],
                 File.read(@path).lines[2..3]
    follow_redirect!
    body = last_response.body
    assert_includes body, '1 dividida'
    assert_equal %w[1 6 16 20], body.scan(/name="choice\[(\d+)\]\[account\]"/).flatten
    # The row says what the split left, and the note of its parts starts from that amount.
    assert_includes body, '<span class="status missing">sin clasificar</span><data class="debit" value="-399.5">'
    assert_includes body, '<code>Expenses:Home:Supplies</code><data class="debit" value="-99.5">-99.50</data>'
    assert_includes body, '<p class="rest note" data-whole="399.5" hidden>'
    assert_includes body, '<p class="rest note" data-whole="205.5" hidden>'
  end

  def test_a_part_that_cannot_be_written_is_422_on_its_row_and_keeps_what_was_typed
    save('1' => { account: 'Expenses:Utilities:Phone',
                  parts: [{ account: 'Expenses:Home:Supplies', amount: '499' }] })

    assert_equal 422, last_response.status
    assert_includes last_response.body, '<span class="status failed">El monto de la parte debe ser mayor que cero ' \
                                        'y menor que 499.00 MXN</span>'
    assert_includes last_response.body, 'name="choice[1][parts][][account]" value="Expenses:Home:Supplies"'
    assert_includes last_response.body, 'name="choice[1][parts][][amount]" value="499"'
    assert_equal STATEMENT, File.read(@path)

    save('1' => { account: 'Expenses:Utilities:Phone', parts: [{ account: '', amount: '10' }] })

    assert_includes last_response.body, 'Falta la cuenta de la parte'
    assert_equal STATEMENT, File.read(@path)
  end

  def test_a_part_on_a_missing_account_offers_to_open_it_and_the_click_opens_it
    choice = { '1' => { account: 'Expenses:Utilities:Phone',
                        parts: [{ account: 'Assets:Por-cobrar:Ana', amount: '99' }] } }
    save(choice)

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'No existe la cuenta Assets:Por-cobrar:Ana'
    assert_includes last_response.body, 'name="open[]" value="Assets:Por-cobrar:Ana"'

    post '/accounts/AMEX/2610/review', digest: Digest::SHA256.hexdigest(STATEMENT), open: 'Assets:Por-cobrar:Ana',
                                       choice: choice

    assert_equal 303, last_response.status
    assert_includes main, "2026-10-01 open Assets:Por-cobrar:Ana\n"
    assert_includes File.read(@path), "  Assets:Por-cobrar:Ana  99.00 MXN\n"
  end

  # MetaSegura takes only dollars: the row gives them, for the pesos that a part left on it.
  def test_an_account_in_another_currency_gets_its_amount_for_the_total_of_the_row
    File.write(File.join(@dir, 'main.beancount'), "2020-01-01 open Assets:Meta USD\n", mode: 'a')
    save('1' => { account: 'Assets:Meta', foreign: '26.05', narration: 'Ahorro', rule: '1', pattern: 'PORTAL' },
         '15' => { account: 'Assets:Meta', foreign: '150',
                   parts: [{ account: 'Expenses:Home:Supplies', amount: '150' }] })

    assert_equal 303, last_response.status
    text = File.read(@path)
    assert_includes text, "  Liabilities:Amex  -499.00 MXN\n  Assets:Meta  26.05 USD @@ 499.00 MXN\n"
    assert_includes text, "  Assets:Meta  150.00 USD @@ 3,000.00 MXN\n  Expenses:Home:Supplies  150.00 MXN\n"
    assert_equal RULES, File.read(@rules), 'a rule cannot hold the amount'
  end

  def test_an_account_in_another_currency_without_its_amount_is_422_on_its_row
    File.write(File.join(@dir, 'main.beancount'), "2020-01-01 open Assets:Meta USD\n", mode: 'a')
    save('1' => { account: 'Assets:Meta', foreign: '' }, '5' => { account: 'Assets:Meta', foreign: '10,5' })

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'La cuenta Assets:Meta solo acepta USD: falta el monto en USD'
    assert_includes last_response.body, 'El monto en USD debe ser un número mayor que cero'
    assert_includes last_response.body, 'name="choice[5][foreign]" value="10,5"'
    assert_includes last_response.body, 'data-currencies="{&quot;Assets:Meta&quot;:&quot;USD&quot;}"'
    assert_equal STATEMENT, File.read(@path)
  end

  # The form sends the hidden field too: it counts for nothing on an account in the row's currency.
  def test_the_amount_in_another_currency_is_ignored_on_an_account_that_takes_the_row
    save('1' => { account: 'Expenses:Utilities:Phone', foreign: '26.05' })

    assert_equal 303, last_response.status
    assert_includes File.read(@path), "  Liabilities:Amex  -499.00 MXN\n  Expenses:Utilities:Phone\n"
  end

  # A rule cannot hold a split, so the Siempre box of a divided row counts for nothing.
  def test_a_divided_row_makes_no_rule
    save('15' => { account: 'Expenses:Travel:Flights', rule: '1', pattern: 'UNITED AIRLINES HOUSTON',
                   parts: [{ account: 'Expenses:Home:Supplies', amount: '150' }] })

    assert_equal 303, last_response.status
    assert_equal RULES, File.read(@rules)
    assert_includes File.read(@path), "  Expenses:Travel:Flights  3,000.00 MXN\n  Expenses:Home:Supplies  150.00 MXN\n"
    assert_includes File.read(@path).lines[18..].join, 'Expenses:FIXME'
  end

  def test_a_rule_pattern_must_start_the_description_and_be_new
    save('1' => { account: 'Expenses:Utilities:Phone', rule: '1', pattern: 'TELCEL' },
         '5' => { account: 'Expenses:Home:Supplies', rule: '1', pattern: 'AMAZON' })

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'El movimiento no empieza con'
    assert_includes last_response.body, 'Ya hay una regla «AMAZON»'
    assert_equal STATEMENT, File.read(@path)
    assert_equal RULES, File.read(@rules)
  end

  # A job or a pull changed the file after the page loaded: the lines may point elsewhere now.
  def test_a_stale_form_is_409_and_shows_the_statement_as_it_is_now
    save({ '1' => { account: 'Expenses:Utilities:Phone' } }, 'old')

    assert_equal 409, last_response.status
    assert_includes last_response.body, 'cambió'
    assert_includes last_response.body, %(name="digest" value="#{Digest::SHA256.hexdigest(STATEMENT)}")
    assert_includes last_response.body, 'name="choice[1][account]" value=""'
    assert_equal STATEMENT, File.read(@path)
    assert_empty @repo.messages
  end

  def test_a_save_that_adds_ledger_errors_puts_both_files_back
    @checker.errors = lambda {
      File.read(@path).include?('Flights') ? [{ code: 'E1001', message: 'nope', file: 'x', line: 1 }] : []
    }
    save('15' => { account: 'Expenses:Travel:Flights', rule: '1', pattern: 'UNITED AIRLINES HOUSTON' })

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'E1001 nope'
    assert_equal STATEMENT, File.read(@path)
    assert_equal RULES, File.read(@rules)
    assert_empty @repo.messages
  end

  def test_saving_the_last_rows_returns_to_the_movements
    save('1' => { account: 'Expenses:Utilities:Phone' }, '5' => { account: 'Expenses:Home:Supplies' },
         '15' => { account: 'Expenses:Travel:Flights' }, '19' => { account: 'Expenses:Travel:Flights' })

    assert_equal 'http://example.org/accounts/AMEX/2610?classified=4', last_response.location
    follow_redirect!
    assert_includes last_response.body, '4 clasificadas'
    refute_includes last_response.body, '/review"'
  end

  def test_a_save_with_no_choices_commits_nothing
    save('1' => { account: '', payee: '' }, '5' => { payee: 'Amazon', narration: '' })

    assert_equal 'http://example.org/accounts/AMEX/2610/review?classified=0', last_response.location
    assert_equal STATEMENT, File.read(@path)
    assert_empty @repo.messages
  end

  def test_a_push_failure_keeps_the_save_and_says_so
    @repo.failure = 'rejected'
    save('1' => { account: 'Expenses:Utilities:Phone' })

    assert_includes File.read(@path), 'Expenses:Utilities:Phone'
    follow_redirect!
    assert_includes last_response.body, 'no se pudo subir: rejected'
  end

  def test_review_is_404_where_the_pipeline_has_no_rules
    path = Dineritos::Config.statement_path('CETES', '2610', 'beancount')
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "2026-10-01 * \"X\"\n  Expenses:FIXME 100 MXN\n  Assets:CETES -100 MXN\n")

    get '/accounts/CETES/2610/review'
    assert_equal 404, last_response.status

    post '/accounts/CETES/2610/review', digest: Digest::SHA256.hexdigest(File.read(path))
    assert_equal 404, last_response.status
  end

  def test_the_review_page_links_inside_the_ledger
    get '/accounts/AMEX/2610/review', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_includes last_response.body, %(action="#{LEDGER_ROOT}/accounts/AMEX/2610/review")
    assert_ledger_links last_response.body
  end

  # The first guess is already in the field: the buttons are the others.
  def test_each_row_starts_with_its_first_guess_and_offers_the_others
    guesses(TELCEL => %w[Expenses:Utilities:Phone Expenses:Home:Supplies Expenses:Travel:Flights])

    get '/accounts/AMEX/2610/review'

    body = last_response.body
    assert_includes body, 'name="choice[1][account]" value="Expenses:Utilities:Phone"'
    assert_includes body, 'Otras: <button type="button" class="guess" data-account="Expenses:Home:Supplies">'
    refute_includes body, 'data-account="Expenses:Utilities:Phone"'
    assert_includes body, 'name="choice[15][account]" value=""'
  end

  # A field that no longer holds the first guess offers it again.
  def test_a_refused_save_keeps_the_account_that_the_person_cleared
    guesses(TELCEL => %w[Expenses:Utilities:Phone])

    save('1' => { account: '' }, '15' => { account: 'Expenses:Nope' })

    assert_equal 422, last_response.status
    assert_includes last_response.body, 'name="choice[1][account]" value=""'
    assert_includes last_response.body,
                    'Sugeridas: <button type="button" class="guess" data-account="Expenses:Utilities:Phone">'
  end

  def test_sugerir_shows_only_while_there_are_no_guesses_and_a_model
    Dineritos::App.client = Client.new
    get '/accounts/AMEX/2610/review'
    assert_includes last_response.body, 'action="/accounts/AMEX/2610/suggest"'

    guesses(TELCEL => %w[Expenses:Utilities:Phone])
    get '/accounts/AMEX/2610/review'
    refute_includes last_response.body, '/suggest"'

    Dineritos::App.client = nil
    File.delete(Dineritos::Suggestions.path('AMEX', '2610'))
    without_env('OPENAI_API_KEY') { get '/accounts/AMEX/2610/review' }
    refute_includes last_response.body, '/suggest"'
  end

  # The call runs as a corrida, never in the request; its page leads back to Revisar.
  def test_sugerir_queues_a_corrida_that_writes_the_guesses
    Dineritos::App.client = Client.new

    post '/accounts/AMEX/2610/suggest'

    assert_equal 303, last_response.status
    job = Dineritos::App.jobs.find(last_response.location[%r{/jobs/(.+)\z}, 1])
    assert_equal 'Sugerencias AMEX 2610', job.label
    get '/accounts/AMEX/2610/review'
    assert_includes last_response.body, %(href="/jobs/#{job.id}">#{ORBIT}Sugiriendo cuentas</a>)
    refute_includes last_response.body, '/suggest"'

    Dineritos::App.jobs.work_one

    assert_equal ['ok', "Sugerencias guardadas: 1\n"], [job.status, job.output]
    get "/jobs/#{job.id}"
    assert_includes last_response.body, 'href="/accounts/AMEX/2610/review">Revisar</a>'
    get '/accounts/AMEX/2610/review'
    assert_includes last_response.body, 'name="choice[1][account]" value="Expenses:Utilities:Phone"'
  end
end
