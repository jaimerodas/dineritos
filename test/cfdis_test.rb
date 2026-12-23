# frozen_string_literal: true

require 'test_helper'

class CfdisTest < Minitest::Test
  include TestHelpers

  Cfdis = Dineritos::Cfdis
  RFC = 'PEPJ800101AB1'
  ALL = %w[ingreso deduccion emitida nomina pago intereses renta].freeze

  def setup
    enter_db_ledger
    use_rfc('test', RFC)
    @pdfs = Dineritos::LocalPdfs.new(File.join(ENV.fetch('DATA_DIR'), 'bucket'))
  end

  def teardown = leave_test_ledger

  def use_rfc(ledger_id, rfc)
    Dineritos::Ledger.update(ledger_id, rfc: rfc)
    Dineritos::Ledger.current = Dineritos::Ledger.find(ledger_id)
  end

  def xml(name) = File.binread(fixture_path("cfdi/#{name}.xml"))
  def store(*names) = names.map { |name| Cfdis.store(xml(name), pdfs: @pdfs) }
  def uuid(number) = "aaaaaaaa-0000-4000-8000-00000000000#{number}"
  def pesos(amount) = (amount * 1_000_000).round

  # A personal deduction that is paid later states no form. Its payment receipt does, and a
  # payment in cash counts in the cash of the year.
  def test_a_deduction_that_is_paid_later_takes_the_form_of_its_receipt
    Cfdis.store(xml('deduccion').sub('FormaPago="01"', 'FormaPago="99"').sub('MetodoPago="PUE"', 'MetodoPago="PPD"'),
                pdfs: @pdfs)

    assert_equal([0], Cfdis.year('test', 2025).deductions.map { |row| row[:cash] })

    Cfdis.store(xml('pago').sub('AAAAAAAA-0000-4000-8000-000000000001', 'AAAAAAAA-0000-4000-8000-000000000002')
                           .sub('FormaDePagoP="03"', 'FormaDePagoP="01"'), pdfs: @pdfs)

    assert_equal([pesos(800)], Cfdis.year('test', 2025).deductions.map { |row| row[:cash] })
  end

  def test_store_writes_the_row_its_lines_and_the_xml
    stored, = store('ingreso')

    assert_equal Cfdis::Stored.new(uuid(1), true), stored
    row = Cfdis.find('test', uuid(1))
    assert_equal ['recibido', 'vigente', 'TIE010101AB2', pesos(1044)],
                 row.values_at('direction', 'status', 'issuer_rfc', 'total')
    assert_equal [['Jabón de manos, 500 ml', 0], ['Papel, 12 rollos', 1]],
                 Dineritos::DB.execute('SELECT description, position FROM cfdi_lines ORDER BY position').map(&:values)
    assert_equal xml('ingreso'), File.binread(@pdfs.path("frijolero/cfdi/#{uuid(1)}.xml"))
  end

  def test_the_same_document_again_changes_nothing_and_puts_nothing
    store('nomina')
    FileUtils.rm_rf(File.join(ENV.fetch('DATA_DIR'), 'bucket'))

    assert_equal [Cfdis::Stored.new(uuid(4), false)], store('nomina')
    counts = %w[cfdis cfdi_lines].map { |table| Dineritos::DB.first("SELECT COUNT(*) n FROM #{table}")['n'] }
    assert_equal [1, 9], counts
    assert_nil @pdfs.path("frijolero/cfdi/#{uuid(4)}.xml")
  end

  def test_the_direction_comes_from_the_rfc_of_the_ledger
    store('ingreso', 'emitida')

    assert_equal(%w[recibido emitido], [1, 3].map { |n| Cfdis.find('test', uuid(n))['direction'] })
  end

  # A document of somebody else, or a ledger that has not said whose documents it takes.
  def test_a_document_of_another_rfc_is_refused_and_nothing_is_kept
    use_rfc('test', 'OTRA800101AB1')
    error = assert_raises(Dineritos::CfdiDocument::Invalid) { store('ingreso') }
    assert_includes error.message, 'no es de OTRA800101AB1'

    Dineritos::DB.execute('UPDATE ledgers SET rfc = NULL')
    Dineritos::Ledger.current = Dineritos::Ledger.find('test')
    assert_includes assert_raises(Dineritos::CfdiDocument::Invalid) { store('ingreso') }.message, 'Falta el RFC'

    assert_empty Cfdis.years('test')
    refute_path_exists File.join(ENV.fetch('DATA_DIR'), 'bucket')
  end

  def test_a_bucket_failure_keeps_no_row_so_a_second_try_works
    failing = Object.new
    def failing.put(*, **) = raise(Dineritos::S3::Error, 'S3 PUT failed (503)')

    assert_raises(Dineritos::S3::Error) { Cfdis.store(xml('ingreso'), pdfs: failing) }

    assert_nil Cfdis.find('test', uuid(1))
    assert store('ingreso').first.created
  end

  def test_each_ledger_has_its_own_documents
    other = Dineritos::Ledger.create(owner_id: 1, name: 'Otro')
    store('ingreso')
    use_rfc(other.id, RFC)

    assert store('ingreso').first.created, 'the other ledger did not have it'
    assert_path_exists @pdfs.path("#{other.pdf_prefix}/cfdi/#{uuid(1)}.xml")
    assert_equal [2025], Cfdis.years('test')

    Dineritos::Ledger.destroy(other, @pdfs)

    assert_nil Cfdis.find(other.id, uuid(1))
    assert_nil @pdfs.path("#{other.pdf_prefix}/cfdi/#{uuid(1)}.xml")
    assert Cfdis.find('test', uuid(1)), 'the first ledger keeps its own'
    assert_equal 2, Dineritos::DB.first('SELECT COUNT(*) n FROM cfdi_lines')['n'],
                 'the lines of the deleted one went too'
  end

  def test_years_and_the_list_with_its_filters
    store(*ALL)
    list = ->(**filters) { Cfdis.list('test', 2025, **filters).map { |row| row['uuid'][-1].to_i } }

    assert_equal [2025], Cfdis.years('test'), 'the payroll and the interest of 2026 belong to 2025'
    assert_equal [6, 4, 7, 2, 5, 3, 1], list.call, 'the latest first'
    assert_equal [3], list.call(direction: 'emitido')
    assert_equal [4], list.call(type: 'N')
    assert_equal [6, 7], list.call(type: 'R')
    assert_equal [2], list.call(use: 'D01')
    assert_equal [5], list.call(query: 'telefonos')
    assert_equal [6], list.call(query: 'BAN010101AB6', type: 'R')
    assert_equal [1], list.call(party: 'TIE010101AB2'), 'the documents of one party, by its whole RFC'
    assert_empty list.call(party: 'TIE0')
    assert_equal [6, 4, 7, 2, 5, 3, 1], list.call(unlinked: true), 'a key of the page is ignored'
    assert_equal [1], list.call(query: 'rollos'), 'what a document says was bought'
    assert_equal [2], list.call(query: '8000-000000000002'), 'a part of the folio fiscal'
    assert_empty list.call(query: '%')
    assert_empty Cfdis.list('test', 2024)
  end

  def test_the_tax_year_adds_up_each_block
    store(*ALL)
    year = Cfdis.year('test', 2025)

    assert_equal [{ taxed: pesos(10_200), exempt: pesos(300), isr: pesos(1900), imss: pesos(250), other: pesos(150),
                    net: pesos(8200), rfc: 'PAT010101AB4', name: 'PATRON DE EJEMPLO', count: 1 }], year.payroll
    assert_equal [{ type: '16', amount: pesos(600), isr: pesos(70.5), iva: 0, nominal: pesos(1000), real: pesos(600),
                    loss: 0, rfc: 'BAN010101AB6', name: 'BANCO DE EJEMPLO', count: 1 },
                  { type: '05', amount: pesos(123.24), isr: pesos(12.32), iva: pesos(19.71), nominal: nil, real: nil,
                    loss: 0, rfc: 'FON010101AB7', name: 'FON010101AB7', count: 1 }], year.retentions
    assert_equal [{ subtotal: pesos(20_500), tax: 0, isr: 0, iva: 0, total: pesos(20_500), rfc: 'XEXX010101000',
                    name: 'Acme, Inc.', count: 1 }], year.issued, 'dollars at the rate of the invoice'
    assert_equal [{ use: 'D01', count: 1, total: pesos(800), cash: pesos(800) }], year.deductions
    assert_equal [{ subtotal: pesos(900), tax: pesos(144), isr: 0, iva: 0, total: pesos(1044), rfc: 'TIE010101AB2',
                    name: 'TIENDA DE EJEMPLO & HIJOS', count: 1 }], year.others, 'no deduction and no payment receipt'
  end

  # A purchase is in no figure: it is not income, and the return does not take it.
  def test_the_other_invoices_change_no_figure
    store('nomina')
    before = Cfdis.year('test', 2025).totals
    store('ingreso')

    assert_equal before, Cfdis.year('test', 2025).totals
  end

  def test_a_credit_note_takes_away_from_its_issuer
    store('ingreso')
    Cfdis.store(xml('ingreso').sub('TipoDeComprobante="I"', 'TipoDeComprobante="E"')
                              .sub('8000-000000000001', '8000-000000000011'), pdfs: @pdfs)

    assert_equal([[2, 0]], Cfdis.year('test', 2025).others.map { |row| row.values_at(:count, :total) })
  end

  # Each figure is a sum of totals of the tables: salary 10,500, retenciones 1,123.24 (the
  # nominal interest and the rent) and invoices 20,500; ISR 1,900 + 82.82 and IVA 19.71;
  # IMSS 250 and other payroll deductions 150.
  def test_the_totals_of_the_year_add_up_the_tables
    store(*ALL)

    assert_equal({ income: pesos(32_123.24), withheld: pesos(2002.53), payroll_deductions: pesos(400),
                   net: pesos(29_720.71), personal: pesos(800) }, Cfdis.year('test', 2025).totals)
  end

  # For a salary, the net is what the employer deposited.
  def test_the_net_of_a_salary_is_its_deposit
    store('nomina')

    assert_equal pesos(8200), Cfdis.year('test', 2025).totals[:net]
  end

  def test_a_cancelled_document_counts_in_nothing
    store(*ALL)
    Dineritos::DB.execute("UPDATE cfdis SET status = 'cancelado'")

    assert_equal Cfdis::Year.new(payroll: [], retentions: [], issued: [], deductions: [], others: []),
                 Cfdis.year('test', 2025)
  end

  # Every foreign client has the RFC XEXX010101000, so the name tells them apart, and a
  # name written in two ways is one client. A credit note takes away.
  def test_issued_invoices_group_foreign_clients_by_name
    store('emitida')
    [{ 'Acme, Inc.' => 'ACME INC', '12:00:00' => '13:00:00' }, { 'Acme, Inc.' => 'Bolt LLC', '"20.50"' => '"10"' },
     { 'TipoDeComprobante="I"' => 'TipoDeComprobante="E"', 'SubTotal="1000.00" Total="1000.00"' =>
       'SubTotal="100.00" Total="100.00"' }].each_with_index do |changes, i|
      another = changes.merge('8000-000000000003' => "8000-0000000000#{i + 1}3")
      Cfdis.store(another.reduce(xml('emitida')) { |text, (from, to)| text.sub(from, to) }, pdfs: @pdfs)
    end

    assert_equal([['ACME INC', 3, pesos(38_950)], ['Bolt LLC', 1, pesos(10_000)]],
                 Cfdis.year('test', 2025).issued.map { |row| row.values_at(:name, :count, :total) })
  end
end
