# frozen_string_literal: true

require 'test_helper'
require 'rack/test'

# Facturas: /facturas, /facturas/lista, the XML of a document and /api/cfdi.
class FacturasTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  RFC = 'PEPJ800101AB1'
  ALL = %w[ingreso deduccion emitida nomina pago intereses renta].freeze

  def setup
    enter_db_ledger
    Dineritos::Ledger.update('test', rfc: RFC)
    Dineritos::Ledger.current = Dineritos::Ledger.find('test')
    without_env(*Dineritos::S3::ENV_KEYS) { @pdfs = Dineritos::App.s3 }
    Dineritos::App.s3 = @pdfs
  end

  def teardown
    Dineritos::App.s3 = nil
    leave_test_ledger
  end

  def app = Dineritos::App
  def in_ledger = { 'SCRIPT_NAME' => LEDGER_ROOT }
  def xml(name) = File.binread(fixture_path("cfdi/#{name}.xml"))
  def store(*names) = names.each { |name| Dineritos::Cfdis.store(xml(name), pdfs: @pdfs) }
  def main = last_response.body[%r{<main\b.*</main>}m]
  def cell(label, text) = %(<td class="amount" data-label="#{label}">#{text}</td>)

  # `count` constancias of rent, each of another issuer: FON010110AB7, FON010111AB7, ...
  def rents(count)
    count.times do |i|
      xml = xml('renta').sub('FON010101AB7', "FON0101#{i + 10}AB7").sub('8000-000000000007', "8000-0000000001#{i + 10}")
      Dineritos::Cfdis.store(xml, pdfs: @pdfs)
    end
  end

  def send_xml(body, scope: 'cfdi')
    post '/api/cfdi', body, 'CONTENT_TYPE' => 'application/xml', 'dineritos.api_scope' => scope
    JSON.parse(last_response.body)
  end

  # The answer has what bin/cfdi lists of the document: its day, the other party and its total.
  def test_the_api_takes_a_document_once
    payroll = { 'uuid' => 'aaaaaaaa-0000-4000-8000-000000000004', 'fecha' => '2026-01-02', 'clase' => 'cfdi',
                'tipo' => 'N', 'direccion' => 'recibido', 'nombre' => 'PATRON DE EJEMPLO', 'total' => '8200.00',
                'moneda' => 'MXN' }

    assert_equal payroll.merge('nueva' => true), send_xml(xml('nomina'))
    assert_equal 201, last_response.status
    assert_equal 'application/json', last_response.content_type

    assert_equal payroll.merge('nueva' => false), send_xml(xml('nomina'))
    assert_equal 200, last_response.status
    assert_equal [2025], Dineritos::Cfdis.years('test')
    assert_equal 'Acme, Inc.', send_xml(xml('emitida'))['nombre'], 'the client of an issued one'
  end

  # What bin/cfdi asks before it goes to the SAT: whose documents the ledger takes, and the
  # day of the latest one of each request that it presents.
  def test_the_api_says_the_day_of_the_latest_document_of_each_kind
    get '/api/cfdi', {}, 'dineritos.api_scope' => 'cfdi'

    assert_equal({ 'rfc' => RFC, 'recibidos' => nil, 'emitidos' => nil, 'retenciones' => nil },
                 JSON.parse(last_response.body))

    store(*ALL)
    get '/api/cfdi', {}, 'dineritos.api_scope' => 'cfdi'

    assert_equal 'application/json', last_response.content_type
    assert_equal({ 'rfc' => RFC, 'recibidos' => '2026-01-02', 'emitidos' => '2025-04-01',
                   'retenciones' => '2026-02-17' }, JSON.parse(last_response.body))
  end

  def test_the_dates_need_a_token_of_the_scope_too
    %w[upload read].each do |scope|
      get '/api/cfdi', {}, 'dineritos.api_scope' => scope

      assert_equal 401, last_response.status
    end
  end

  # A token that uploads statements or reads the ledger writes no document.
  def test_the_api_needs_a_token_of_its_scope
    %w[upload read].each do |scope|
      send_xml(xml('nomina'), scope: scope)

      assert_equal 401, last_response.status
    end
    assert_empty Dineritos::Cfdis.years('test')
  end

  def test_the_api_refuses_what_is_not_a_document_of_the_ledger_with_a_reason
    { 'hola' => 'no es XML', xml('ingreso').sub(RFC, 'OTRA800101AB1') => 'no es de PEPJ800101AB1',
      'x' * (Dineritos::CfdiDocument::MAX_BYTES + 5) => '512 KB' }.each do |body, reason|
      assert_includes send_xml(body).fetch('error'), reason
      assert_equal 422, last_response.status
    end
    assert_empty Dineritos::Cfdis.years('test')
  end

  def test_a_bucket_failure_is_a_502_and_keeps_nothing
    failing = Object.new
    def failing.put(*, **) = raise(Dineritos::S3::Error, 'S3 PUT failed (503)')
    Dineritos::App.s3 = failing

    assert_equal({ 'error' => 'S3 PUT failed (503)' }, send_xml(xml('nomina')))
    assert_equal 502, last_response.status
    assert_empty Dineritos::Cfdis.years('test')
  end

  def test_an_empty_page_says_what_to_do_next
    get '/facturas', {}, in_ledger

    assert_equal 200, last_response.status
    assert_includes main, '<code>bin/cfdi</code>'
    assert_includes main, %(href="#{LEDGER_ROOT}/tokens")

    Dineritos::DB.execute('UPDATE ledgers SET rfc = NULL')
    Dineritos::Ledger.current = Dineritos::Ledger.find('test')
    get '/facturas/lista', {}, in_ledger

    assert_includes main, %(Pon el RFC en la <a href="#{LEDGER_ROOT}/ledger">configuración</a>)
    assert_ledger_links(last_response.body)
  end

  def test_the_tax_year_shows_each_block_and_links_to_its_documents
    store(*ALL)

    get '/facturas', {}, in_ledger

    assert_equal 200, last_response.status
    assert_ledger_links(last_response.body)
    list = "#{LEDGER_ROOT}/facturas/lista?period=2025&amp;"
    assert_includes main, %(<a href="#{list}tipo=N&amp;rfc=PAT010101AB4">PATRON DE EJEMPLO</a>)
    assert_includes main, cell('Gravado', '10,200.00')
    assert_includes main, cell('ISR retenido', '1,900.00')
    assert_includes main, cell('IMSS', '250.00')
    assert_includes main, 'BANCO DE EJEMPLO</a><span class="note">Intereses</span>'
    assert_includes main, cell('Monto', '1,000.00') + cell('Interés real', '600.00')
    assert_includes main, 'FON010101AB7</a><span class="note">Arrendamiento</span></th>' \
                          "#{cell('Documentos', 1)}#{cell('Monto', '123.24')}#{cell('Interés real', '')}"
    assert_includes main, '<tr class="total"><th scope="row">Total</th>' \
                          "#{cell('Documentos', 2)}#{cell('Monto', '1,123.24')}"
    assert_includes main, 'q=Acme%2C+Inc.">Acme, Inc.</a>'
    assert_includes main, cell('Total', '20,500.00')
    assert_includes main, %(<a href="#{list}uso=D01">Honorarios médicos, dentales y hospitalarios</a>)
    assert_includes main, cell('En efectivo', '800.00')
  end

  # A person with a salary and no clients sees no table of clients.
  def test_a_year_shows_only_the_tables_that_have_documents
    store('nomina', 'renta')

    get '/facturas', {}, in_ledger

    assert_equal ['Sueldos y salarios', 'Intereses y otras retenciones'], main.scan(%r{<h2>(.*?)</h2>}).flatten
    refute_includes main, 'interés nominal', 'the note about interest goes with a row of interest'
  end

  def test_the_year_starts_with_its_figures
    store(*ALL)

    get '/facturas', {}, in_ledger

    assert_equal [['Ingresos', '32,123.24'], ['Impuestos retenidos', '2,002.53'], ['Deducciones de nómina', '400.00'],
                  ['Neto', '29,720.71'], ['Deducciones personales', '800.00']],
                 main[%r{<dl class="figures">.*?</dl>}m].scan(%r{<dt>(.*?)</dt><dd>(.*?)</dd>})
    assert_operator main.index('<dl class="figures">'), :<, main.index('<h2>')
    # Each figure says what it adds up.
    assert_equal 5, main.scan(/<div(?: class="result")? title="[^"]{20,}"><dt>/).size
  end

  # A person with clients and no salary sees no figure of payroll.
  def test_a_figure_of_zero_deductions_does_not_show
    store('emitida')

    get '/facturas', {}, in_ledger

    figures = main[%r{<dl class="figures">.*?</dl>}m].scan(%r{<dt>(.*?)</dt>}).flatten
    assert_equal ['Ingresos', 'Impuestos retenidos', 'Neto'], figures
  end

  # Crowdfunding gives one issuer per project. One row more than the ten would be an
  # "Otros" of one row, so eleven rows show whole.
  def test_a_long_table_shows_its_ten_largest_rows_and_adds_up_the_rest
    rents(11)
    get '/facturas', {}, in_ledger

    refute_includes main, 'Otros'
    assert_includes main, 'FON010120AB7'

    rents(13)
    get '/facturas', {}, in_ledger

    assert_equal 10, main.scan(/>FON0101\d\dAB7</).size
    refute_includes main, 'FON010120AB7'
    others = %(<a href="#{LEDGER_ROOT}/facturas?period=2025&amp;todas=1">Otros 3 renglones</a>)
    sums = { 'Documentos' => 3, 'Monto' => '369.72', 'Interés real' => '', 'Pérdida' => '0.00',
             'ISR retenido' => '36.96', 'IVA retenido' => '59.13' }
    assert_includes main, %(<tr><th scope="row">#{others}</th>#{sums.map { |label, sum| cell(label, sum) }.join}</tr>)
    assert_includes main, '<tr class="total"><th scope="row">Total</th>' \
                          "#{cell('Documentos', 13)}#{cell('Monto', '1,602.12')}"
    # The CSS takes the rule from under a total that is the last row.
    assert_match %r{<tr class="total">(?:(?!</tr>).)*</tr></tbody>}m, main
    assert_ledger_links(last_response.body)
  end

  def test_otros_opens_every_row_with_a_way_back
    rents(13)

    get '/facturas', { todas: '1' }, in_ledger

    assert_equal 13, main.scan(/>FON0101\d\dAB7</).size
    refute_includes main, 'Otros'
    assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas?period=2025">Ver solo los 10 mayores</a>)
    assert_includes main, cell('Monto', '1,602.12')
  end

  # A year of plain purchases has their table and no figures: every one would be zero.
  def test_the_other_invoices_have_the_last_table
    store('ingreso')

    get '/facturas', {}, in_ledger

    assert_equal ['Otras facturas que recibiste'], main.scan(%r{<h2>(.*?)</h2>}).flatten
    refute_includes main, 'class="figures"'
    link = "#{LEDGER_ROOT}/facturas/lista?period=2025&amp;direccion=recibido&amp;rfc=TIE010101AB2"
    assert_includes main, %(<tr><th scope="row"><a href="#{link}">TIENDA DE EJEMPLO &amp; HIJOS</a></th>) +
                          cell('Documentos', 1) + cell('Subtotal', '900.00') + cell('IVA', '144.00') +
                          cell('Total', '1,044.00')

    store(*ALL)
    get '/facturas', {}, in_ledger

    assert_equal 'Otras facturas que recibiste', main.scan(%r{<h2>(.*?)</h2>}).flatten.last
  end

  # A year of payment receipts only: its documents are in the list.
  def test_a_year_with_no_table_points_to_the_list
    store('pago')

    get '/facturas', {}, in_ledger

    assert_empty main.scan('<h2>')
    refute_includes main, 'class="figures"'
    assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/lista?period=2025">lista</a>)
    assert_ledger_links(last_response.body)
  end

  # The year of the URL when the ledger has documents of it, else the latest.
  def test_the_year_menu_offers_the_years_with_documents
    store('ingreso')
    Dineritos::Cfdis.store(xml('deduccion').sub('Fecha="2025', 'Fecha="2024'), pdfs: @pdfs)

    get '/facturas', {}, in_ledger

    assert_includes main, '<option value="2025" selected>2025</option><option value="2024">2024</option>'
    assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas?period=2024" aria-label="Anterior">)
    assert_includes main, '<span aria-hidden="true">&rsaquo;</span>', 'no year after the latest'

    get '/facturas', { period: '2024' }, in_ledger

    assert_includes main, '<option value="2024" selected>'
    assert_includes main, 'Honorarios médicos'

    get '/facturas', { period: '1999' }, in_ledger

    assert_includes main, '<option value="2025" selected>'
  end

  def test_the_list_shows_the_documents_of_the_year_with_their_xml
    store(*ALL)

    get '/facturas/lista', {}, in_ledger

    assert_equal 200, last_response.status
    assert_ledger_links(last_response.body)
    assert_includes main, '<h2>7 documentos</h2>'
    assert_includes main, 'aria-current="true">CFDIs</a>'
    assert_includes main, 'TIENDA DE EJEMPLO &amp; HIJOS</a>' \
                          '<span class="note">TIE010101AB2 · Jabón de manos, 500 ml y 1 más</span>'
    assert_includes main, 'Acme, Inc.</a>' \
                          '<span class="note">XEXX010101000 · emitida · Servicios de ingeniería de software</span>'
    assert_includes main, 'FON010101AB7</a><span class="note">FON010101AB7</span>', 'a retención has no concept'
    refute_includes main, 'class="total"', 'the whole year has no total: issued and received do not add up'
    assert_includes main, '<td class="amount" data-label="Total">1,000.00 USD</td>'
    assert_includes main, '<td data-label="Tipo">Ingreso · D01</td>'
    assert_includes main, '<td data-label="Tipo">Arrendamiento</td>'
    assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000001/xml")
  end

  def test_the_list_filters_and_the_year_menu_keeps_the_filters
    store(*ALL)

    get '/facturas/lista', { tipo: 'R', q: 'banco', direccion: 'recibido' }, in_ledger

    assert_includes main, '<h2>1 documento</h2>'
    assert_includes main, 'BANCO DE EJEMPLO'
    refute_includes main, 'FON010101AB7'
    refute_includes main, 'aria-label="Anterior"', 'the ledger has one year'
    assert_includes main, '<option value="R" selected>Retenciones</option>'
    %w[direccion tipo q].each { |name| assert_includes main[/<form[^>]*class="period".*?<select/m], %(name="#{name}") }

    get '/facturas/lista', { uso: 'D01', tipo: 'nope', direccion: "' OR 1=1" }, in_ledger

    assert_includes main, '<h2>1 documento con uso D01</h2>'

    get '/facturas/lista', { q: 'nadie' }, in_ledger

    assert_includes main, 'Ningún documento de 2025 con esos filtros'
  end

  # The tables of the tax year open the list of one party: one level under the year, with
  # the name of the party as its title.
  def test_the_list_of_one_party_has_its_name_and_the_way_back_to_the_year
    store(*ALL)

    get '/facturas/lista', { direccion: 'recibido', rfc: 'TIE010101AB2' }, in_ledger

    assert_ledger_links(last_response.body)
    year = "#{LEDGER_ROOT}/facturas?period=2025"
    assert_includes main, %(<div class="account-nav"><a href="#{year}">‹ Año fiscal 2025</a></div>)
    assert_includes main, '<div class="account-head"><h1>TIENDA DE EJEMPLO &amp; HIJOS</h1>'
    refute_includes main, '>CFDIs</a>'
    assert_includes last_response.body, '<title>TIENDA DE EJEMPLO &amp; HIJOS · Facturas'
    assert_includes main, '<h2>1 documento</h2>'
    assert_includes main[/<form[^>]*role="search".*?<select/m], '<input type="hidden" name="rfc" value="TIE010101AB2">'
    page = "#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000001?direccion=recibido&amp;rfc=TIE010101AB2"
    assert_includes main, %(<th scope="row"><a href="#{page}">Jabón de manos, 500 ml y 1 más</a></th>),
                    'every row has the same party, so the concept leads'
    assert_includes main, '<th>Concepto</th>'

    get '/facturas/lista', { rfc: 'TIE0' }, in_ledger

    assert_includes main, '<h2>7 documentos</h2>', 'a part of an RFC is no party'
    assert_includes main, 'aria-current="true">CFDIs</a>'

    get '/facturas/lista', { rfc: 'ZZZ010101ZZ9' }, in_ledger

    assert_includes main, '<h1>ZZZ010101ZZ9</h1>', 'a party with no document this year has its RFC'
    assert_includes main, 'Ningún documento de 2025'
  end

  def test_the_list_keeps_the_use_when_the_person_searches
    store(*ALL)

    get '/facturas/lista', { uso: 'D01' }, in_ledger

    assert_includes main[/<form[^>]*role="search".*?<select/m], '<input type="hidden" name="uso" value="D01">'
  end

  # A filtered list of one direction adds up, in pesos: the whole year does not.
  def test_a_filtered_list_ends_with_its_total
    store(*ALL)

    get '/facturas/lista', { direccion: 'recibido' }, in_ledger

    assert_includes main, '<tr class="total"><th scope="row">Total</th><td></td><td></td>' \
                          '<td class="amount" data-label="Total">10,767.24</td><td></td><td></td></tr>'

    Dineritos::DB.execute("UPDATE cfdis SET status = 'cancelado' WHERE uuid LIKE '%2'")
    get '/facturas/lista', { direccion: 'recibido' }, in_ledger

    assert_includes main, '<td class="amount" data-label="Total">9,967.24</td>', 'a cancelled one counts in nothing'

    get '/facturas/lista', { direccion: 'emitido' }, in_ledger

    refute_includes main, 'class="total"', 'one row needs no total'
  end

  # A document that a transaction of the ledger names says so, and "Sin ligar" leaves it out.
  def test_the_list_says_which_documents_are_in_the_ledger
    store('ingreso', 'deduccion')
    write_statement(<<~BEAN)
      2025-03-11 * "Tienda" "Jabón"
        cfdi: "aaaaaaaa-0000-4000-8000-000000000001"
        Liabilities:BBVA  -1,044.00 MXN
        Expenses:Home
    BEAN

    get '/facturas/lista', {}, in_ledger

    file = "#{LEDGER_ROOT}/files/accounts/BBVA%20TDC/BBVA%20TDC%202503.beancount#L1"
    assert_includes main, %(<td><a class="status ok" href="#{file}">en el ledger</a></td>)
    assert_equal 1, main.scan('class="status ok"').size
    assert_includes main, '<td></td>', 'an empty cell has nothing inside: a phone hides it'
    assert_ledger_links(last_response.body)

    get '/facturas/lista', { sin_ligar: '1' }, in_ledger

    assert_includes main, '<h2>1 documento</h2>'
    assert_includes main, 'Ana Médica Dávila'
    refute_includes main, 'TIENDA DE EJEMPLO'
    assert_includes main, '<input type="checkbox" name="sin_ligar" value="1" checked>'
    page = "#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000002?sin_ligar=1"
    assert_includes main, %(<a href="#{page}">Ana Médica Dávila</a>)
  end

  # The page of a document keeps the filters of the list that the person came from: its way
  # back goes to that list, and its arrows to the documents around it there. The list has the
  # latest first, so the earlier document is the next row.
  def test_a_document_goes_back_to_its_list_and_to_the_documents_around_it
    store(*ALL)
    page = ->(number) { "#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-00000000000#{number}?direccion=recibido" }

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000002', { direccion: 'recibido' }, in_ledger

    assert_ledger_links(last_response.body)
    list = "#{LEDGER_ROOT}/facturas/lista?period=2025&amp;direccion=recibido"
    assert_includes main, %(<a href="#{list}">‹ CFDIs de 2025</a>)
    assert_includes main, %(<span class="period"><a href="#{page.call(5)}" aria-label="Anterior">&lsaquo;</a>) +
                          %(<a href="#{page.call(7)}" aria-label="Siguiente">&rsaquo;</a></span>)

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001', { direccion: 'recibido' }, in_ledger

    later = %(<a href="#{page.call(5)}" aria-label="Siguiente">&rsaquo;</a>)
    assert_includes main, %(<span class="period"><span aria-hidden="true">&lsaquo;</span>#{later}</span>),
                    'the first of the year'

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000003', { direccion: 'recibido' }, in_ledger

    assert_equal 200, last_response.status
    refute_includes main, 'aria-label="Anterior"', 'a document that the list does not have has no arrows'
  end

  # A search looks in the year of the page, and says which other years have results.
  def test_a_search_says_which_other_years_have_results
    store(*ALL)
    Dineritos::DB.execute("UPDATE cfdis SET year = 2024 WHERE uuid LIKE '%1'")

    get '/facturas/lista', { period: '2025', q: 'rollos', direccion: 'recibido' }, in_ledger

    assert_includes main, 'Ningún documento de 2025 con esos filtros'
    other = "#{LEDGER_ROOT}/facturas/lista?period=2024&amp;direccion=recibido&amp;q=rollos"
    assert_includes main, %(<p class="note">En otros años: <a href="#{other}">2024 (1)</a></p>)

    get '/facturas/lista', { period: '2024', q: 'rollos' }, in_ledger

    assert_includes main, '<h2>1 documento</h2>'
    refute_includes main, 'En otros años'

    get '/facturas/lista', { period: '2025' }, in_ledger

    refute_includes main, 'En otros años', 'only a search says it'
  end

  def test_a_cancelled_document_says_so_in_the_list
    store('ingreso')
    Dineritos::DB.execute("UPDATE cfdis SET status = 'cancelado'")

    get '/facturas/lista', {}, in_ledger

    assert_includes main, 'TIE010101AB2 · cancelada'
  end

  # On disk, the URL is the app's own /pdfs route, which serves the XML as XML.
  def test_the_xml_of_a_document_is_the_file_that_came_in
    store('ingreso')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001/xml', {}, in_ledger

    assert_equal 302, last_response.status
    location = URI(last_response.headers['Location']).path
    assert_equal "#{LEDGER_ROOT}/pdfs/frijolero/cfdi/aaaaaaaa-0000-4000-8000-000000000001.xml", location

    get location.delete_prefix(LEDGER_ROOT), {}, in_ledger

    assert_equal xml('ingreso'), last_response.body.b
    assert_includes last_response.content_type, 'xml'
  end

  def test_the_xml_of_an_unknown_or_malformed_uuid_is_a_404
    store('ingreso')
    other = Dineritos::Ledger.create(owner_id: 1, name: 'Otro')
    Dineritos::Ledger.update(other.id, rfc: RFC)
    Dineritos::Ledger.with(Dineritos::Ledger.find(other.id)) { store('nomina') }

    ['aaaaaaaa-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000099', '..%2F..%2Fx'].each do |uuid|
      get "/facturas/#{uuid}/xml", {}, in_ledger

      assert_equal 404, last_response.status, uuid
    end
  end

  # The page of a purchase: who it is from, its states, what was bought, and the rest folded.
  def test_a_document_has_its_page_from_its_xml
    store('ingreso')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001', {}, in_ledger

    assert_equal 200, last_response.status
    assert_ledger_links(last_response.body)
    assert_includes last_response.body, '<title>TIENDA DE EJEMPLO &amp; HIJOS · Facturas'
    assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/lista?period=2025">‹ CFDIs de 2025</a>)
    assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000001/xml">XML</a>)
    assert_includes main, '<h1>TIENDA DE EJEMPLO &amp; HIJOS</h1>'
    assert_includes main, '<p class="note">Factura recibida · 2025-03-10 · TIE010101AB2</p>'
    assert_includes main, '<p class="note states">Sin ligar · Tarjeta de crédito</p>'
    assert_includes main, '<data value="1044000000">1,044.00 MXN</data>'
    assert_includes main, '<tr><th scope="row">Jabón de manos, 500 ml' \
                          "</th>#{cell('Cantidad', 2)}#{cell('Precio unitario', '250.00')}" \
                          "#{cell('Descuento', '100.00')}#{cell('Importe', '500.00')}</tr>"
    assert_includes main, '<div><dt>IVA 16%</dt><dd>144.00</dd></div><div><dt>Total</dt><dd>1,044.00</dd></div>'
    refute_includes main, '<h2>Conceptos</h2>', 'the table says what it is'

    seen, folded = main.split('<details class="fiscal">')
    refute_includes seen, '53131600', 'no code of the SAT before the fold'
    refute_includes seen, 'JUAN PEREZ PEREZ', 'the receiver is the person'
    assert_includes folded, '<summary>Datos fiscales</summary>'
    assert_includes folded, '<p>JUAN PEREZ PEREZ</p>'
    assert_includes folded, '<div><dt>Folio</dt><dd>A 17</dd></div>'
    assert_includes folded, '<div><dt>Folio fiscal</dt><dd>AAAAAAAA-0000-4000-8000-000000000001</dd></div>'
  end

  # A column that no row fills does not show.
  def test_a_document_hides_a_column_that_is_empty
    Dineritos::Cfdis.store(xml('ingreso').gsub(' Descuento="100.00"', ''), pdfs: @pdfs)

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001', {}, in_ledger

    assert_equal 200, last_response.status
    seen = main.split('<details class="fiscal">').first
    assert_includes seen, cell('Importe', '500.00')
    refute_includes seen, 'Descuento</th>'
  end

  # The other documents of the party in the year are one click away.
  def test_a_document_links_to_the_other_documents_of_its_party
    store('ingreso')
    Dineritos::Cfdis.store(xml('ingreso').sub('8000-000000000001', '8000-0000000000A1'), pdfs: @pdfs)

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001', {}, in_ledger

    list = "#{LEDGER_ROOT}/facturas/lista?period=2025&amp;rfc=TIE010101AB2"
    assert_includes main, %(TIE010101AB2 · <a href="#{list}">2 documentos en 2025</a></p>)
    assert_ledger_links(last_response.body)
  end

  # A personal deduction says so, and one paid in cash needs a look.
  def test_a_personal_deduction_says_so_and_warns_of_cash
    store('deduccion')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000002', {}, in_ledger

    assert_includes main, '<p class="note states">Sin ligar · ' \
                          'Deducción personal: Honorarios médicos, dentales y hospitalarios · ' \
                          '<span class="status missing">Pagada en efectivo</span></p>'

    Dineritos::DB.execute("UPDATE cfdis SET payment_form = '04', status = 'cancelado'")
    get '/facturas/aaaaaaaa-0000-4000-8000-000000000002', {}, in_ledger

    assert_includes main, 'hospitalarios · Tarjeta de crédito · <span class="status blocked">Cancelada</span></p>'
  end

  # A payroll receipt: the pay date and the period, each block of lines, and the sums that
  # give the deposit. The facts of the worker are fiscal.
  def test_a_payroll_receipt_adds_up_to_its_deposit
    store('nomina')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000004', {}, in_ledger

    assert_equal 200, last_response.status
    assert_includes main, '<h1>PATRON DE EJEMPLO</h1>'
    assert_includes main, '<p class="note">Recibo de nómina · pagado el 2025-12-30 · 2025-12-16 a 2025-12-31 · ' \
                          '15 días · PAT010101AB4</p>'
    seen, folded = main.split('<details class="fiscal">')
    assert_equal %w[Percepciones Deducciones], seen.scan(%r{<h2>(.*?)</h2>}).flatten.uniq.first(2)
    refute_includes seen, 'Pago de nómina', 'the one concept of a payroll receipt says nothing'
    assert_includes seen, '<dl class="facts sums"><div><dt>Percepciones</dt><dd>10,500.00</dd></div>'
    assert_includes seen, '<div><dt>Deducciones</dt><dd>-2,300.00</dd></div>' \
                          '<div><dt>Neto</dt><dd>8,200.00</dd></div></dl>'
    assert_includes folded, '<h2>Nómina</h2>'
  end

  # A document in another currency has its total in pesos too, at its own rate.
  def test_a_document_in_another_currency_has_its_total_in_pesos
    store('emitida')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000003', {}, in_ledger

    assert_includes main, '<h1>Acme, Inc.</h1>'
    assert_includes main, 'Factura emitida · 2025-04-01 · XEXX010101000'
    assert_includes main, '1,000.00 USD<span class="note">20,500.00 MXN</span></data>'
  end

  # A retención is what it withheld and what its complement states: nothing of it is folded.
  def test_a_retencion_shows_its_period_and_its_complement
    store('intereses')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000006', {}, in_ledger

    assert_equal 200, last_response.status
    assert_includes main, '<h1>BANCO DE EJEMPLO</h1>'
    assert_includes main, 'Constancia de retenciones: Intereses · 2026-02-17 · Meses 01 a 12 de 2025 · BAN010101AB6'
    assert_includes main, '<p class="note states">Sin ligar</p>', 'a retención states no payment form'
    seen = main.split('<details class="fiscal">').first
    assert_includes seen, '<h2>Impuestos retenidos</h2>'
    assert_includes seen, '<dt>Interés real</dt>'
  end

  # The transactions of the ledger that name the document (CfdiLinks), in the order of their dates.
  def test_a_document_links_to_its_transactions_in_the_ledger
    store('ingreso')
    write_statement(<<~BEAN)
      2025-03-11 * "Tienda" "Jabón"
        cfdi: "aaaaaaaa-0000-4000-8000-000000000001"
        Liabilities:BBVA  -1,000.00 MXN
        Expenses:Home

      2025-03-02 * "ANTICIPO TIENDA"
        cfdi: "aaaaaaaa-0000-4000-8000-000000000001"
        Liabilities:BBVA  -44.00 MXN
        Expenses:Home
    BEAN

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001', {}, in_ledger

    file = "#{LEDGER_ROOT}/files/accounts/BBVA%20TDC/BBVA%20TDC%202503.beancount"
    lines = %(<a href="#{file}#L6">2025-03-02 ANTICIPO TIENDA</a>, <a href="#{file}#L1">2025-03-11 Tienda: Jabón</a>)
    state = '<span class="status ok">En el ledger</span>'
    assert_includes main, %(<p class="note states">#{state} #{lines} · Tarjeta de crédito</p>)
    assert_ledger_links(last_response.body)
  end

  # The printed representation: the document in full, with what paper needs to stand for
  # it: the QR code of the SAT's check, the certificates, the seals, the original string of
  # the stamp, the total in words and the legend.
  def test_a_document_has_its_printed_representation
    store('ingreso')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001/impresa', {}, in_ledger

    assert_equal 200, last_response.status
    assert_ledger_links(last_response.body)
    assert_includes last_response.body, '<title>TIE010101AB2 A 17</title>', 'the name of the saved file'
    assert_includes last_response.body, %(<a href="#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000001">)
    refute_includes last_response.body, 'class="side"'
    assert_includes main, '<h1>TIENDA DE EJEMPLO &amp; HIJOS</h1>'
    assert_includes main, '<p class="kind">Factura</p>'
    assert_includes main, '<div><dt>Folio</dt><dd>A 17</dd></div>' \
                          '<div><dt>Folio fiscal</dt><dd>AAAAAAAA-0000-4000-8000-000000000001</dd></div>' \
                          '<div><dt>Fecha de emisión</dt><dd>2025-03-10 09:58:12</dd></div>'
    assert_includes main, '<p class="name">JUAN PEREZ PEREZ</p>'
    assert_includes main, '<span class="note">53131600 · 1_B000000001_1</span>', 'the codes of the SAT'
    assert_includes main, cell('Unidad', 'H87')
    assert_includes main, '<span class="label">Importe con letra</span>Mil cuarenta y cuatro pesos 00/100 M.N.</p>'
    assert_includes main, '<div><dt>Total</dt><dd>1,044.00</dd></div>'
    assert_match(/<svg class="qr" viewBox="0 0 \d+ \d+"[^>]*><path d="(M\d+ \d+h1v1h-1z)+"/, main)
    assert_includes main, '<div><dt>Certificado del emisor</dt><dd>00001000000000000001</dd></div>' \
                          '<div><dt>Certificado del SAT</dt><dd>00001000000000000000</dd></div>' \
                          '<div><dt>Fecha y hora de certificación</dt><dd>2025-03-10 10:00:00</dd></div>' \
                          '<div><dt>RFC del proveedor de certificación</dt><dd>AAA010101AAA</dd></div>'
    assert_includes main, '<dt>Sello digital del emisor</dt><dd>x</dd>'
    assert_includes main, '<dt>Sello digital del SAT</dt><dd>x</dd>'
    assert_includes main, '<dt>Cadena original del complemento de certificación digital del SAT</dt>' \
                          '<dd>||1.1|AAAAAAAA-0000-4000-8000-000000000001|2025-03-10T10:00:00|AAA010101AAA|x|' \
                          '00001000000000000000||</dd>'
    assert_includes main, '<p class="legend">Este documento es una representación impresa de un CFDI</p>'
  end

  # The page of a document leads to it.
  def test_a_document_links_to_its_printed_representation
    store('ingreso')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001', {}, in_ledger

    assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000001/impresa">Imprimir</a>)
  end

  # A retención prints with its seals and no QR code: the format of its code was not found to
  # check. A payment receipt and a retención have no total in words.
  def test_a_retencion_prints_without_a_qr_code
    store('intereses', 'pago')

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000006/impresa', {}, in_ledger

    assert_equal 200, last_response.status
    assert_includes main, '<p class="kind">Constancia de retenciones: Intereses</p>'
    assert_includes main, '<h2>Impuestos retenidos</h2>'
    assert_includes main, '<dt>Certificado del emisor</dt><dd>00001000000000000006</dd>'
    refute_includes main, '<svg'
    refute_includes main, 'Importe con letra'

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000005/impresa', {}, in_ledger

    assert_equal 200, last_response.status
    assert_includes main, '<p class="kind">Recibo de pago</p>'
    assert_includes main, '<svg class="qr"'
    refute_includes main, 'Importe con letra'
  end

  # The gate of the page of a document is the gate of this one, and a file that fails goes
  # to that page, which says so.
  def test_the_printed_representation_is_for_a_document_of_the_ledger
    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001/impresa', {}, in_ledger

    assert_equal 404, last_response.status

    store('ingreso')
    File.delete(@pdfs.path('frijolero/cfdi/aaaaaaaa-0000-4000-8000-000000000001.xml'))
    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001/impresa', {}, in_ledger

    assert_equal 302, last_response.status
    assert_equal "#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000001", URI(last_response.location).path
  end

  # A fake of Reports for the links: the postings on the person's accounts, and a check of
  # the ledger that passes, or that finds `broken` once the file has a link.
  class Books
    attr_accessor :broken
    attr_reader :asked

    def initialize(posts) = @posts = posts

    def own_postings(from, to, text: nil)
      @asked = text
      @posts.select { |post| post[:date].between?(from, to) && post[:text].downcase.include?(text.to_s.downcase) }
    end

    def check
      (@checks = @checks.to_i + 1).even? && broken ? [{ code: 'E0', message: 'roto', file: 'x', line: 1 }] : []
    end
  end

  class Commits
    attr_reader :messages

    def initialize = @messages = []
    def commit_and_push(message) = @messages << message
  end

  STATEMENT = 'accounts/BBVA TDC/BBVA TDC 2503.beancount'
  DOC = 'aaaaaaaa-0000-4000-8000-000000000001'

  # The document of the fixture, a statement with `transactions` ([date, amount, words]),
  # and the fakes. Yields the books, the commits and the pick of each transaction.
  def with_books(*transactions)
    store('ingreso')
    write_statement(transactions.map { |date, amount, words| <<~BEAN }.join)
      #{date} * "#{words}"
        Liabilities:BBVA  #{amount} MXN
        Expenses:Home

    BEAN
    books = Books.new(transactions.each_with_index.map do |(date, amount, words), index|
      { date: Date.iso8601(date), text: words, file: STATEMENT, line: (index * 4) + 2, account: 'Liabilities:BBVA',
        amount: BigDecimal(amount), currency: 'MXN' }
    end)
    Dineritos::App.reports = books
    Dineritos::App.repo = commits = Commits.new
    yield books, commits, transactions.each_index.map { |index| Dineritos::CfdiCandidates.pick(STATEMENT, (index * 4) + 1) }
  ensure
    Dineritos::App.reports = Dineritos::App.repo = nil
  end

  def statement_text = File.read(File.join(Dineritos::Config.ledger_dir, STATEMENT))

  # A document without a link shows the transactions that it can explain, and the one with
  # its amount comes ticked.
  def test_a_document_offers_the_transactions_that_it_can_explain
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-03-12', '-1100.00', 'RESTAURANTE'],
               ['2025-03-12', '-99.00', 'OTRA']) do |_, _, picks|
      get "/facturas/#{DOC}", { rfc: 'TIE010101AB2' }, in_ledger

      assert_equal 200, last_response.status
      assert_ledger_links(last_response.body)
      assert_includes main, '<details class="linker" open>'
      assert_includes main, '<summary>Ligar a una transacción<span class="note"> · 2 candidatas</span></summary>'
      assert_includes main, %(<form method="post" action="#{LEDGER_ROOT}/facturas/#{DOC}/ligar?rfc=TIE010101AB2">)
      assert_includes main, %(<input type="checkbox" name="pick[]" value="#{picks[0]}" checked>) +
                            '<time>2025-03-11</time><span>TIENDA<span class="note">Liabilities:BBVA</span></span>' \
                            '<data value="-1044.0">-1,044.00 MXN</data>'
      near = '<span class="note">Liabilities:BBVA · monto cercano</span>'
      assert_includes main, %(value="#{picks[1]}"><time>2025-03-12</time><span>RESTAURANTE#{near})
      refute_includes main, 'OTRA'
    end
  end

  # The save writes the document of the URL in the line of each ticked transaction, as one
  # commit, and goes back to the page with the filters of its list.
  def test_ligar_writes_the_document_in_each_ticked_transaction
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-03-12', '-1100.00', 'RESTAURANTE']) do |_, commits, picks|
      post "/facturas/#{DOC}/ligar?rfc=TIE010101AB2", { pick: picks, uuid: 'aaaaaaaa-0000-4000-8000-000000000099' },
           in_ledger

      assert_equal 302, last_response.status
      assert_equal "#{LEDGER_ROOT}/facturas/#{DOC}?rfc=TIE010101AB2", URI(last_response.location).request_uri
      assert_equal <<~BEAN, statement_text
        2025-03-11 * "TIENDA"
          cfdi: "#{DOC}"
          Liabilities:BBVA  -1044.00 MXN
          Expenses:Home

        2025-03-12 * "RESTAURANTE"
          cfdi: "#{DOC}"
          Liabilities:BBVA  -1100.00 MXN
          Expenses:Home

      BEAN
      assert_equal ['Factura de TIENDA DE EJEMPLO & HIJOS: ligada a 2025-03-12 RESTAURANTE, 2025-03-11 TIENDA'],
                   commits.messages
      refute_includes statement_text, '000000000099', 'a UUID of the form is no link'
    end
  end

  # A linked document lists its transactions with "Quitar", and they are no candidates.
  def test_a_linked_document_can_lose_a_link
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-03-12', '-1044.00', 'TIENDA DOS']) do |_, commits, picks|
      post "/facturas/#{DOC}/ligar", { pick: [picks[0]] }, in_ledger
      get "/facturas/#{DOC}", {}, in_ledger

      linked = Dineritos::CfdiCandidates.pick(STATEMENT, 1)
      assert_includes main, '<details class="linker">'
      assert_includes main, '<summary>Cambiar las ligas</summary>'
      assert_includes main, %(<form method="post" action="#{LEDGER_ROOT}/facturas/#{DOC}/desligar">)
      assert_includes main, %(<input type="hidden" name="pick[]" value="#{linked}"><button>Quitar</button>)
      refute_includes main, %(type="checkbox" name="pick[]" value="#{linked}")
      refute_includes main, ' checked', 'nothing comes ticked for a document that has a link'

      post "/facturas/#{DOC}/desligar", { pick: [linked] }, in_ledger

      assert_equal 302, last_response.status
      refute_includes statement_text, 'cfdi:'
      assert_equal 'Factura de TIENDA DE EJEMPLO & HIJOS: sin la liga a 2025-03-11 TIENDA', commits.messages.last
    end
  end

  # A transaction that names another document keeps it: the new one goes after a space.
  def test_ligar_adds_to_the_line_that_a_transaction_has
    with_books(['2025-03-11', '-1044.00', 'TIENDA']) do
      other = 'aaaaaaaa-0000-4000-8000-000000000042'
      linked = statement_text.sub("\n", %(\n  cfdi: "#{other}"\n))
      File.write(File.join(Dineritos::Config.ledger_dir, STATEMENT), linked)

      post "/facturas/#{DOC}/ligar", { pick: [Dineritos::CfdiCandidates.pick(STATEMENT, 1)] }, in_ledger

      assert_equal 302, last_response.status
      assert_includes statement_text, %(\n  cfdi: "#{other} #{DOC}"\n)
    end
  end

  # A file that changed under the page is a 409, and nothing is written: not the pick that
  # still reads the same either.
  def test_ligar_refuses_a_transaction_that_changed
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-03-12', '-1100.00', 'RESTAURANTE']) do |_, commits, picks|
      changed = statement_text.sub('"TIENDA"', '"TIENDA" "Jabón"')
      File.write(File.join(Dineritos::Config.ledger_dir, STATEMENT), changed)

      post "/facturas/#{DOC}/ligar", { pick: picks }, in_ledger

      assert_equal 409, last_response.status
      assert_equal changed, statement_text
      assert_empty commits.messages
    end
  end

  # A ledger that does not validate with the link stays as it was.
  def test_ligar_puts_the_file_back_when_the_ledger_does_not_validate
    with_books(['2025-03-11', '-1044.00', 'TIENDA']) do |books, commits, picks|
      before = statement_text
      books.broken = true

      post "/facturas/#{DOC}/ligar", { pick: picks }, in_ledger

      assert_equal 422, last_response.status
      assert_includes last_response.body, 'roto'
      assert_equal before, statement_text
      assert_empty commits.messages
    end
  end

  # The gates: the document must be one of the ledger, and a pick must name a file of it.
  def test_ligar_takes_only_a_document_and_a_file_of_the_ledger
    with_books(['2025-03-11', '-1044.00', 'TIENDA']) do |_, commits, picks|
      post '/facturas/aaaaaaaa-0000-4000-8000-000000000077/ligar', { pick: picks }, in_ledger

      assert_equal 404, last_response.status

      post "/facturas/#{DOC}/ligar", { pick: ['../../etc/passwd.beancount|1|abcdef0123456789'] }, in_ledger

      assert_equal 404, last_response.status

      post "/facturas/#{DOC}/ligar", { pick: ['not a pick', { 'a' => 'b' }] }, in_ledger

      assert_equal 302, last_response.status, 'nothing to write'
      post "/facturas/#{DOC}/otra", { pick: picks }, in_ledger

      assert_equal 404, last_response.status
      assert_empty commits.messages
      refute_includes statement_text, 'cfdi:'
    end
  end

  # A search by words replaces the candidates, whatever the amount.
  def test_a_search_replaces_the_candidates
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-05-02', '-20.00', 'Transferencia a la tienda']) do |books|
      get "/facturas/#{DOC}", { buscar: ' transferencia ', q: 'jabón' }, in_ledger

      assert_equal 'transferencia', books.asked
      assert_includes main, '<details class="linker" open>'
      assert_includes main, '<time>2025-05-02</time><span>Transferencia a la tienda'
      refute_includes main, '<time>2025-03-11</time>'
      refute_includes main, ' checked'
      assert_includes main, '<input type="hidden" name="q" value="jabón">'
      assert_includes main, '<input type="search" name="buscar" value="transferencia"'

      get "/facturas/#{DOC}", { buscar: 'nada' }, in_ledger

      assert_includes main, 'Ninguna transacción tiene esas palabras.'
    end
  end

  # "Por ligar" shows each document that has one sure transaction, ticked, and says how
  # many other documents of the year have no link.
  def test_por_ligar_shows_each_document_with_its_one_transaction
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-03-12', '-99.00', 'OTRA']) do |_, _, picks|
      store('deduccion')
      get '/facturas/por-ligar', { period: '2025' }, in_ledger

      assert_equal 200, last_response.status
      assert_ledger_links(last_response.body)
      assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/lista?period=2025">CFDIs</a>)
      assert_includes main, 'aria-current="true">Por ligar</a>'
      assert_includes main, '<h2>1 documento con su transacción</h2>'
      assert_includes main, %(<form method="post" action="#{LEDGER_ROOT}/facturas/por-ligar?period=2025">)
      label = 'aria-label="Ligar TIENDA DE EJEMPLO &amp; HIJOS, 2025-03-10"'
      assert_includes main, %(<input type="checkbox" name="pair[]" value="#{DOC}|#{picks[0]}" checked #{label}>)
      assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/#{DOC}">TIENDA DE EJEMPLO &amp; HIJOS</a>)
      file = "#{LEDGER_ROOT}/files/accounts/BBVA%20TDC/BBVA%20TDC%202503.beancount#L1"
      account = '<span class="note">Liabilities:BBVA</span></div></td>'
      assert_includes main, %(<td data-label="Transacción"><div><a href="#{file}">2025-03-11 TIENDA</a>#{account})
      assert_includes main, cell('Total', '1,044.00')
      list = "#{LEDGER_ROOT}/facturas/lista?period=2025&amp;sin_ligar=1"
      assert_includes main, %(Otros 1 documento de 2025 sigue sin ligar: <a href="#{list}">verlo</a>.)
      refute_includes main, 'OTRA'
    end
  end

  # The save finds the pairs again and writes the ticked ones, in one commit. A value of
  # the form that is no pair of the server writes nothing.
  def test_por_ligar_writes_the_ticked_pairs_that_the_server_finds
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-03-12', '-99.00', 'OTRA']) do |_, commits, picks|
      before = statement_text
      post '/facturas/por-ligar?period=2025',
           { pair: ["aaaaaaaa-0000-4000-8000-000000000099|#{picks[0]}", "#{DOC}|#{picks[1]}", { 'a' => 'b' }] },
           in_ledger

      assert_equal 302, last_response.status
      assert_equal before, statement_text
      assert_empty commits.messages

      post '/facturas/por-ligar?period=2025', { pair: ["#{DOC}|#{picks[0]}"] }, in_ledger

      assert_equal 302, last_response.status
      assert_equal "#{LEDGER_ROOT}/facturas/por-ligar?period=2025", URI(last_response.location).request_uri
      assert_equal before.sub("\n", %(\n  cfdi: "#{DOC}"\n)), statement_text
      assert_equal ['Facturas de 2025: 1 ligada a su transacción'], commits.messages

      get '/facturas/por-ligar', { period: '2025' }, in_ledger

      assert_includes main, 'Ningún documento de 2025 sin ligar tiene una sola transacción con su monto.'
      refute_includes main, 'pair[]'
    end
  end

  # A ledger that does not validate with the links stays as it was.
  def test_por_ligar_puts_the_files_back_when_the_ledger_does_not_validate
    with_books(['2025-03-11', '-1044.00', 'TIENDA']) do |books, commits, picks|
      before = statement_text
      books.broken = true

      post '/facturas/por-ligar?period=2025', { pair: ["#{DOC}|#{picks[0]}"] }, in_ledger

      assert_equal 422, last_response.status
      assert_equal before, statement_text
      assert_empty commits.messages
    end
  end

  # A payment receipt is a pair by the day and the amount of its payment, up to ten days.
  # The invoice that it pays is no pair of its own, and it is not counted as left.
  def test_por_ligar_pairs_a_receipt_and_not_its_invoice
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-04-25', '-499.00', 'ABONO']) do |_, commits, picks|
      Dineritos::DB.execute('DELETE FROM cfdi_lines')
      Dineritos::DB.execute('DELETE FROM cfdis')
      store_deferred
      get '/facturas/por-ligar', { period: '2025' }, in_ledger

      assert_includes main, '<h2>1 documento con su transacción</h2>'
      assert_includes main, %(name="pair[]" value="#{PAGO}|#{picks[1]}" checked)
      note = '<span class="note">Jabón de manos, 500 ml y 1 más · recibo de pago</span>'
      assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/#{DOC}#pago-#{PAGO}">TELEFONOS DE EJEMPLO</a>#{note})
      assert_includes main, '<td class="date" data-label="Fecha">2025-05-02</td>'
      refute_includes main, picks[0], 'the charge of the day of the invoice is not offered'
      refute_includes main, 'sin ligar', 'the invoice of the receipt is not left'

      post '/facturas/por-ligar?period=2025', { pair: ["#{PAGO}|#{picks[1]}"] }, in_ledger

      assert_includes statement_text, %(2025-04-25 * "ABONO"\n  cfdi: "#{PAGO}"\n)
      assert_equal ['Facturas de 2025: 1 ligada a su transacción'], commits.messages
    end
  end

  # A link from before names the invoice. The page offers to pass it to the receipt: ticked
  # when the transaction is the one that the receipt finds, and not when it is another.
  def test_por_ligar_passes_a_link_from_an_invoice_to_its_receipt
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-04-30', '-499.00', 'ABONO']) do |_, commits|
      Dineritos::DB.execute('DELETE FROM cfdi_lines')
      Dineritos::DB.execute('DELETE FROM cfdis')
      store_deferred
      text = statement_text.sub(%(2025-04-30 * "ABONO"\n), %(2025-04-30 * "ABONO"\n  cfdi: "#{DOC}"\n))
                           .sub(%(2025-03-11 * "TIENDA"\n), %(2025-03-11 * "TIENDA"\n  cfdi: "#{DOC}"\n))
      File.write(File.join(Dineritos::Config.ledger_dir, STATEMENT), text)
      wrong = "#{DOC}|#{PAGO}|#{Dineritos::CfdiCandidates.pick(STATEMENT, 1)}"
      right = "#{DOC}|#{PAGO}|#{Dineritos::CfdiCandidates.pick(STATEMENT, 6)}"

      get '/facturas/por-ligar', { period: '2025' }, in_ledger

      assert_includes main, '<h2>2 ligas que pasan a su recibo de pago</h2>'
      assert_includes main, %(<form method="post" action="#{LEDGER_ROOT}/facturas/por-ligar/recibos?period=2025">)
      assert_includes main, %(name="move[]" value="#{right}" checked aria-label)
      assert_includes main, %(name="move[]" value="#{wrong}" aria-label), 'not the one that the receipt finds'
      assert_includes main, %(<a href="#{LEDGER_ROOT}/facturas/#{PAGO}">pagado el 2025-05-02</a>)
      assert_ledger_links(last_response.body)

      post '/facturas/por-ligar/recibos?period=2025', { move: [right, "#{DOC}|#{DOC}|#{right.split('|', 3).last}"] },
           in_ledger

      assert_equal 302, last_response.status
      assert_includes statement_text, %(2025-04-30 * "ABONO"\n  cfdi: "#{PAGO}"\n)
      assert_includes statement_text, %(2025-03-11 * "TIENDA"\n  cfdi: "#{DOC}"\n), 'the one without a tick stays'
      assert_equal 'Facturas de 2025: 1 liga pasa a su recibo de pago', commits.messages.last

      get '/facturas/por-ligar', { period: '2025' }, in_ledger

      assert_includes main, '<h2>1 liga que pasa a su recibo de pago</h2>'
    end
  end

  # A document with two transactions of its amount is no pair: its page has them.
  def test_por_ligar_leaves_out_a_document_with_two_transactions
    with_books(['2025-03-11', '-1044.00', 'TIENDA'], ['2025-03-12', '-1044.00', 'TIENDA DOS']) do
      get '/facturas/por-ligar', {}, in_ledger

      assert_includes main, 'Ningún documento de 2025 sin ligar tiene una sola transacción con su monto. ' \
                            '1 documento de 2025 sigue sin ligar: '
      refute_includes main, 'pair[]'
    end
  end

  def test_por_ligar_says_when_the_ledger_cannot_be_read
    with_books do |books|
      books.define_singleton_method(:own_postings) { |*, **| raise Dineritos::Reports::Error, 'sin rledger' }
      get '/facturas/por-ligar', {}, in_ledger

      assert_equal 502, last_response.status
      assert_includes main, 'No se pudo leer el ledger: sin rledger'
    end
  end

  # The way from a transaction to its documents: a row of a statement names each one by its
  # other party. A UUID that the ledger has no document for is text.
  def test_a_row_of_a_statement_links_to_its_documents
    store('ingreso')
    File.write(File.join(Dineritos::Config.ledger_dir, 'config', 'accounts.yaml'),
               %(BBVA TDC:\n  beancount_account: "Liabilities:BBVA"\n))
    write_statement(<<~BEAN)
      2025-03-11 * "Tienda" "Jabón"
        cfdi: "AAAAAAAA-0000-4000-8000-000000000001 aaaaaaaa-0000-4000-8000-000000000099"
        Liabilities:BBVA  -1,044.00 MXN
        Expenses:Home

      2025-03-12 * "Sin factura"
        Liabilities:BBVA  -1.00 MXN
        Expenses:Home
    BEAN

    get '/accounts/BBVA%20TDC/2503', {}, in_ledger

    assert_equal 200, last_response.status
    link = %(<a href="#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000001">TIENDA DE EJEMPLO &amp; HIJOS</a>)
    assert_includes main, %(<p class="invoices">Factura: #{link}, aaaaaaaa-0000-4000-8000-000000000099</p>)
    assert_equal 1, main.scan('class="invoices"').size
    assert_ledger_links(last_response.body)
  end

  # One statement of BBVA TDC, which the main file includes.
  def write_statement(text)
    dir = Dineritos::Config.ledger_dir
    FileUtils.mkdir_p(File.join(dir, 'accounts', 'BBVA TDC'))
    File.write(File.join(dir, 'accounts', 'BBVA TDC', 'BBVA TDC 2503.beancount'), text)
    File.write(File.join(dir, 'main.beancount'), %(include "accounts/BBVA TDC/BBVA TDC 2503.beancount"\n))
  end

  def test_the_list_links_each_document_to_its_page
    store('ingreso')

    get '/facturas/lista', {}, in_ledger

    page = "#{LEDGER_ROOT}/facturas/aaaaaaaa-0000-4000-8000-000000000001"
    assert_includes main, %(<a href="#{page}">TIENDA DE EJEMPLO &amp; HIJOS</a>)
  end

  # The invoice that a payment pays is a link when the ledger has it, and text when not.
  def test_a_payment_links_the_invoices_of_the_ledger
    store('ingreso', 'pago')

    get '/facturas/AAAAAAAA-0000-4000-8000-000000000005', {}, in_ledger

    paid = 'aaaaaaaa-0000-4000-8000-000000000001'
    link = %(<a href="#{LEDGER_ROOT}/facturas/#{paid}">#{paid}</a>)
    assert_includes main, %(<th scope="row">#{link}<span class="note">A 17</span></th>)
    assert_includes main, '<th scope="row">bbbbbbbb-0000-4000-8000-000000000099<span class="note"></span></th>'
    refute_includes main, 'Conceptos'
  end

  PAGO = 'aaaaaaaa-0000-4000-8000-000000000005'

  # The invoice of the fixture as one that is paid later (its form is "Por definir"), and the
  # receipt that pays 499.00 of its 1,044.00.
  def store_deferred
    deferred = xml('ingreso').sub('MetodoPago="PUE"', 'MetodoPago="PPD"').sub('FormaPago="04"', 'FormaPago="99"')
    Dineritos::Cfdis.store(deferred, pdfs: @pdfs)
    Dineritos::Cfdis.store(xml('pago').sub(/<pago20:DoctoRelacionado IdDocumento="BBBB[^>]*>/, ''), pdfs: @pdfs)
  end

  def write_payment(uuid)
    File.write(File.join(Dineritos::Config.ledger_dir, 'config', 'accounts.yaml'),
               %(BBVA TDC:\n  beancount_account: "Liabilities:BBVA"\n))
    write_statement(<<~BEAN)
      2025-05-02 * "Tienda" "Abono"
        cfdi: "#{uuid}"
        Liabilities:BBVA  -499.00 MXN
        Expenses:Home
    BEAN
  end

  # An invoice that is paid later says how through its payment receipt: the state, and a
  # table of its payments. Its links are the ones of its receipts, so it has no box of its own.
  def test_an_invoice_that_is_paid_later_shows_its_payments
    store_deferred

    get "/facturas/#{DOC}", {}, in_ledger

    assert_equal 200, last_response.status
    assert_ledger_links(last_response.body)
    assert_includes main,
                    '<p class="note states">Sin ligar · 1 pago, saldo 545.00 · Transferencia electrónica de fondos</p>'
    refute_includes main, 'class="linker"'
    row = main[%r{<h2>Pagos</h2>.*?</table>}m]
    assert_includes row, %(<tr id="pago-#{PAGO}">)
    assert_includes row, '<th scope="row">2025-05-02</th>'
    assert_includes row, '<td data-label="Forma">Transferencia electrónica de fondos</td>'
    assert_includes row, cell('Pagado', '499.00')
    assert_includes row, cell('Saldo', '545.00')
    assert_includes row, %(<td data-label="En el ledger"><a href="#{LEDGER_ROOT}/facturas/#{PAGO}">Ligar</a></td>)
    assert_includes row,
                    %(<a href="#{LEDGER_ROOT}/facturas/#{PAGO}" aria-label="Recibo de pago del 2025-05-02">Recibo</a>)
  end

  # A transaction names the receipt, and the invoice is in the ledger through it. The link
  # of the transaction goes to the invoice, at that payment.
  def test_a_transaction_that_names_a_receipt_links_its_invoice
    store_deferred
    write_payment(PAGO)
    file = "#{LEDGER_ROOT}/files/accounts/BBVA%20TDC/BBVA%20TDC%202503.beancount#L1"
    line = %(<a href="#{file}">2025-05-02 Tienda: Abono</a>)

    get "/facturas/#{DOC}", {}, in_ledger

    assert_includes main, %(<span class="status ok">En el ledger</span> #{line} · 1 pago, saldo 545.00)
    assert_includes main, %(<td data-label="En el ledger">#{line}</td>)
    refute_includes main, 'class="linker"'

    get "/facturas/#{PAGO}", {}, in_ledger

    assert_includes main, 'Recibo de pago recibido · pagado el 2025-05-02 · TEL010101AB5'
    assert_includes main, %(<span class="status ok">En el ledger</span> #{line} · Transferencia electrónica de fondos)
    assert_includes main, '<data value="499000000">499.00 MXN</data>'
    assert_includes main, '<summary>Cambiar las ligas'

    get '/facturas/lista', { sin_ligar: '1' }, in_ledger

    refute_includes main, DOC
    refute_includes main, PAGO

    get '/accounts/BBVA%20TDC/2503', {}, in_ledger

    page = "#{LEDGER_ROOT}/facturas/#{DOC}#pago-#{PAGO}"
    assert_includes main, %(<p class="invoices">Factura: <a href="#{page}">TELEFONOS DE EJEMPLO</a></p>)
  end

  # A receipt that pays two invoices is read on its own page, which lists them.
  def test_a_receipt_of_two_invoices_is_read_on_its_own_page
    store('ingreso', 'pago')
    write_payment(PAGO)

    get '/accounts/BBVA%20TDC/2503', {}, in_ledger

    page = "#{LEDGER_ROOT}/facturas/#{PAGO}"
    assert_includes main, %(<p class="invoices">Factura: <a href="#{page}">TELEFONOS DE EJEMPLO</a></p>)
  end

  # A link from before the receipt came names the invoice: the receipt shares it, and the
  # invoice keeps the box of its links, to take it out.
  def test_a_receipt_shares_the_link_of_its_invoice
    store_deferred
    write_statement(<<~BEAN)
      2025-03-11 * "Tienda" "Jabón"
        cfdi: "#{DOC}"
        Liabilities:BBVA  -1,044.00 MXN
        Expenses:Home
    BEAN

    get "/facturas/#{PAGO}", {}, in_ledger

    assert_includes main, '<span class="status ok">En el ledger</span>'
    assert_includes main, '<summary>Ligar a una transacción', 'no transaction names the receipt itself'

    get "/facturas/#{DOC}", {}, in_ledger

    assert_includes main, '<summary>Cambiar las ligas'
    page = "#{LEDGER_ROOT}/facturas/por-ligar?period=2025"
    assert_includes main, %(<td data-label="En el ledger"><a href="#{page}">Pasar la liga</a></td>)
  end

  # The list shows what a receipt paid, and its total leaves the receipt out.
  def test_the_list_shows_what_a_receipt_paid
    store_deferred

    get '/facturas/lista', { direccion: 'recibido' }, in_ledger

    assert_includes main, cell('Total', '499.00')
    assert_includes main, %(<tr class="total"><th scope="row">Total</th><td></td><td></td>#{cell('Total', '1,044.00')})

    Dineritos::Cfdis.store(xml('pago').sub('8000-000000000005"/>', '8000-000000000015"/>'), pdfs: @pdfs)
    get '/facturas/lista', { tipo: 'P' }, in_ledger

    assert_includes main, %(<tr class="total"><th scope="row">Total</th><td></td><td></td>#{cell('Total', '998.00')}),
                    'a list of receipts only adds up what was paid'
  end

  def test_the_page_of_an_unknown_or_malformed_uuid_is_a_404
    store('ingreso')
    other = Dineritos::Ledger.create(owner_id: 1, name: 'Otro')
    Dineritos::Ledger.update(other.id, rfc: RFC)
    Dineritos::Ledger.with(Dineritos::Ledger.find(other.id)) { store('nomina') }

    ['aaaaaaaa-0000-4000-8000-000000000004', 'aaaaaaaa-0000-4000-8000-000000000099', '..%2F..%2Fx'].each do |uuid|
      get "/facturas/#{uuid}", {}, in_ledger

      assert_equal 404, last_response.status, uuid
    end
  end

  # The bucket failed or lost the file: the page says so and keeps what the row has.
  def test_a_document_whose_xml_is_gone_says_so
    store('ingreso')
    File.delete(@pdfs.path('frijolero/cfdi/aaaaaaaa-0000-4000-8000-000000000001.xml'))

    get '/facturas/aaaaaaaa-0000-4000-8000-000000000001', {}, in_ledger

    assert_equal 502, last_response.status
    assert_includes main, 'No se pudo leer el XML de este documento'
    assert_includes main, '<h1>TIENDA DE EJEMPLO &amp; HIJOS</h1>'
    assert_includes main, '<p class="note states">Sin ligar · Tarjeta de crédito</p>', 'the row has the states'
    assert_includes main, '<dd>TIENDA DE EJEMPLO &amp; HIJOS</dd>'
    refute_includes main, 'Datos fiscales'
  end

  def test_the_header_has_the_section
    get '/facturas', {}, in_ledger

    assert_includes last_response.body, %(<a href="#{LEDGER_ROOT}/facturas" aria-current="page">Facturas</a>)
  end
end
