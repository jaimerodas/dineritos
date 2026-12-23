# frozen_string_literal: true

require 'test_helper'
require 'date'

class LedgerToolsTest < Minitest::Test
  include TestHelpers

  Tools = Dineritos::LedgerTools
  Reports = Dineritos::Reports

  def setup
    @dir = enter_test_ledger
  end

  def teardown = leave_test_ledger

  # Each call of rledger, as [format, bql], answered in order from `outputs`.
  def with_rledger(*outputs, &)
    @queries = []
    answer = lambda do |*args|
      @queries << [args[4], args.last]
      [outputs.shift || flunk("rledger ran again: #{args.last}"), '', 0]
    end
    Reports.stub(:capture, answer, &)
  end

  def rows(*rows) = JSON.generate(rows: rows)

  def mxn(number) = { 'positions' => [{ 'number' => number, 'currency' => 'MXN' }] }

  def pesos(number) = { 'number' => number, 'currency' => 'MXN' }

  # A posting in MXN, as CONVERT gives it: [id, date, payee, narration], an account and a number.
  def posting(transaction, account, number)
    id, date, payee, narration = transaction
    [id, date, '*', payee, narration, File.join(@dir, 'main.beancount'), 1, account, pesos(number)]
  end

  def test_contexto_gives_today_each_statement_account_and_every_account
    File.write(File.join(@dir, 'config', 'accounts.yaml'), <<~YAML)
      AMEX:
        beancount_account: "Liabilities:AMEX"
        description: "Tarjeta, de crédito"
        cutoff_day: 3
      Plata Banco:
        beancount_account: "Assets:Plata:Cuenta"
        accounts:
          Plata Cuenta: "Assets:Plata:Cuenta"
          Ahorro: "Assets:Plata:Ahorro"
        closed: true
    YAML
    FileUtils.mkdir_p(File.join(@dir, 'accounts', 'AMEX'))
    %w[2609 2610].each { |period| File.write(File.join(@dir, 'accounts', 'AMEX', "AMEX #{period}.beancount"), '') }

    text = with_rledger("cuenta,primero,ultimo,movimientos\nLiabilities:AMEX,2024-01-05,2026-11-02,310\n") do
      Tools.call('contexto', {})
    end

    assert_includes text, "Hoy es #{Date.today.iso8601}. Ledger: Prueba."
    # October's statement closes on November 3. An account with no statement has no date.
    assert_includes text, %(AMEX,Liabilities:AMEX,"Tarjeta, de crédito",2026-11-03,no\n)
    assert_includes text, "Plata Banco,Assets:Plata:Cuenta Assets:Plata:Ahorro,,,sí\n"
    assert_includes text, 'Liabilities:AMEX,2024-01-05,2026-11-02,310'
    assert_equal 'csv', @queries.dig(0, 0)
  end

  def test_resultados_gives_each_account_in_the_sign_of_the_ledger
    out = rows(['Income:Sueldo', mxn('-65000')], ['Expenses:Comida', mxn('1024.505')])

    text = with_rledger(out) { Tools.call('resultados', 'desde' => '2026-11-01', 'hasta' => '2026-11-30') }

    assert_equal "cuenta,monto,moneda\nExpenses:Comida,1024.51,MXN\nIncome:Sueldo,-65000.0,MXN", text
    assert_includes @queries.dig(0, 1), 'date >= 2026-11-01 AND date <= 2026-11-30'
  end

  def test_resultados_without_hasta_ends_today
    with_rledger(rows) { Tools.call('resultados', 'desde' => '2026-01-01') }

    assert_includes @queries.dig(0, 1), "date <= #{Date.today.iso8601}"
  end

  # The same sheet as the page, with its made-up equity rows.
  def test_balance_gives_the_sheet_of_the_day
    sheet = rows(['Assets:Banco', mxn('500')], ['Liabilities:AMEX', mxn('-200')], ['Expenses:Comida', mxn('100')])

    text = with_rledger(sheet, rows(['Assets:Banco', mxn('500')])) { Tools.call('balance', 'fecha' => '2026-11-30') }

    assert_includes text, "Assets:Banco,500.0,MXN\n"
    assert_includes text, 'Liabilities:AMEX,-200.0,MXN'
    assert_includes text, Reports::EARNINGS
    assert_includes @queries.dig(0, 1), 'date <= 2026-11-30'
  end

  def test_movimientos_lists_the_postings_of_the_account_oldest_first
    uber = [7, '2026-11-09', 'Uber', 'viaje']
    tacos = [3, '2026-11-05', 'Tacos, "El Güero"', 'cena']
    index = rows([7, '2026-11-09', 'Uber', 'Expenses:Transporte', pesos('80')],
                 [3, '2026-11-05', 'Tacos, "El Güero"', 'Expenses:Comida', pesos('120.5')])
    page = rows(posting(uber, 'Expenses:Transporte', '80'), posting(uber, 'Liabilities:AMEX', '-80'),
                posting(tacos, 'Expenses:Comida', '120.5'), posting(tacos, 'Assets:Banco', '-120.5'))

    text = with_rledger(index, page) do
      Tools.call('movimientos', 'cuenta' => 'Expenses', 'desde' => '2026-11-01', 'hasta' => '2026-11-30')
    end

    assert_equal <<~TEXT.chomp, text
      Página 1 de 1, 2 transacciones.
      fecha,beneficiario,descripcion,cuenta,monto,moneda,otras_cuentas
      2026-11-05,"Tacos, ""El Güero""",cena,Expenses:Comida,120.5,MXN,Assets:Banco
      2026-11-09,Uber,viaje,Expenses:Transporte,80.0,MXN,Liabilities:AMEX
    TEXT
    assert_includes @queries.dig(0, 1), "account ~ '^Expenses(:|$)'"
    assert_includes @queries.dig(1, 1), 'id IN (3, 7)'
  end

  # The page reads only its own transactions, and a page past the end is the last one.
  def test_movimientos_reads_one_page
    index = rows(*(1..501).map { |id| [id, '2026-11-05', nil, 'Expenses:Comida', pesos('1')] })

    text = with_rledger(index, rows(posting([501, '2026-11-05', nil, 'x'], 'Expenses:Comida', '1'))) do
      Tools.call('movimientos', 'cuenta' => 'Expenses', 'desde' => '2026-11-01', 'pagina' => 9)
    end

    assert_includes text, 'Página 2 de 2, 501 transacciones.'
    assert_includes @queries.dig(1, 1), 'id IN (501)'
  end

  def test_movimientos_filters_by_text_with_the_escape_of_the_journal
    with_rledger(rows) do
      Tools.call('movimientos', 'cuenta' => 'Expenses', 'desde' => '2026-11-01', 'texto' => "o'x")
    end

    assert_includes @queries.dig(0, 1), "payee ~ 'o.x'"
    assert_equal 1, @queries.size, 'an empty page runs no second query'
  end

  # The account goes into a query, and the dates too: nothing of the request gets there as it came.
  def test_a_bad_account_or_date_is_refused_before_rledger
    with_rledger do
      ["Expenses' OR '1", '', nil].each do |account|
        assert_raises(ArgumentError) { Tools.call('movimientos', 'cuenta' => account, 'desde' => '2026-11-01') }
      end
      assert_raises(ArgumentError) { Tools.call('resultados', 'desde' => "2026-11-01 OR account ~ ''") }
      assert_raises(ArgumentError) { Tools.call('resultados', {}) }
      assert_raises(ArgumentError) { Tools.call('balance', 'fecha' => 'ayer') }
    end
  end

  def test_consulta_runs_a_select_as_csv
    text = with_rledger("account\nExpenses:Comida\n") { Tools.call('consulta', 'bql' => "  select account\n") }

    assert_equal "account\nExpenses:Comida\n", text
    assert_equal [['csv', 'select account']], @queries
  end

  # Anything else could be an option of rledger (-o writes a file) or a statement that is not a read.
  def test_consulta_refuses_what_is_not_a_select
    with_rledger do
      ['-o/tmp/x', '--query-file=/etc/passwd', 'CREATE TABLE t (a int)', 'PRINT', 'SELECTED', '', nil].each do |bql|
        error = assert_raises(ArgumentError, bql.inspect) { Tools.call('consulta', 'bql' => bql) }
        assert_equal 'Solo consultas que empiezan con SELECT', error.message
      end
    end
  end

  def test_only_a_tool_can_be_called
    %w[send csv call instance_eval].each do |name|
      assert_raises(ArgumentError) { Tools.call(name, {}) }
    end
  end

  def test_arguments_that_are_not_a_hash_count_as_none
    error = assert_raises(ArgumentError) { Tools.call('resultados', 'desde=2026') }

    assert_equal 'Falta desde', error.message
  end

  # claude.ai refuses a long answer, so a long one ends at a whole line and says that it was cut.
  def test_a_long_answer_is_cut_at_a_line
    line = "2026-11-05,Café Ñ,#{'x' * 60}\n"
    text = with_rledger(line * 2000) { Tools.call('consulta', 'bql' => 'SELECT date, payee, narration') }

    assert_operator text.bytesize, :<, Tools::MAX_BYTES + 200
    body, note = text.split('[Cortado', 2)
    assert_equal [line], body.lines.uniq
    assert_includes note, "van #{Tools::MAX_BYTES} de #{(line * 2000).bytesize} bytes"
  end
end
