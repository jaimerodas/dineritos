# frozen_string_literal: true

require 'test_helper'

class PipelineTest < Minitest::Test
  include TestHelpers

  def test_for_returns_default_when_converter_type_missing
    pipeline = Dineritos::Pipeline.for('beancount_account' => 'Liabilities:Amex')
    assert_instance_of Dineritos::Pipeline::Default, pipeline
  end

  def test_for_returns_default_when_converter_type_nil
    pipeline = Dineritos::Pipeline.for('converter_type' => nil)
    assert_instance_of Dineritos::Pipeline::Default, pipeline
  end

  def test_for_handles_nil_account_config
    pipeline = Dineritos::Pipeline.for(nil)
    assert_instance_of Dineritos::Pipeline::Default, pipeline
  end

  def test_for_returns_cetes_directo_strategy
    pipeline = Dineritos::Pipeline.for('converter_type' => 'cetes_directo')
    assert_instance_of Dineritos::Pipeline::CetesDirecto, pipeline
  end

  def test_for_returns_fintual_strategy
    pipeline = Dineritos::Pipeline.for('converter_type' => 'fintual')
    assert_instance_of Dineritos::Pipeline::Fintual, pipeline
  end

  def test_for_returns_alpaca_strategy_under_both_names
    assert_instance_of Dineritos::Pipeline::Alpaca, Dineritos::Pipeline.for('converter_type' => 'alpaca')
    assert_instance_of Dineritos::Pipeline::Alpaca, Dineritos::Pipeline.for('converter_type' => 'plata')
  end

  def test_for_falls_back_to_default_for_unknown_type
    pipeline = Dineritos::Pipeline.for('converter_type' => 'unknown_bank')
    assert_instance_of Dineritos::Pipeline::Default, pipeline
  end

  def test_default_runs_detailer
    pipeline = Dineritos::Pipeline::Default.new({})
    assert pipeline.runs_detailer?
  end

  def test_cetes_directo_skips_detailer
    pipeline = Dineritos::Pipeline::CetesDirecto.new({})
    refute pipeline.runs_detailer?
  end

  def test_fintual_skips_detailer
    pipeline = Dineritos::Pipeline::Fintual.new({})
    refute pipeline.runs_detailer?
  end

  def test_default_summary_counts_transactions
    pipeline = Dineritos::Pipeline::Default.new({})
    data = { 'transactions' => [{ 'amount' => -10 }, { 'amount' => 5 }] }
    assert_includes pipeline.summary(data), 'Found 2 transactions'
  end

  def test_default_summary_handles_empty
    pipeline = Dineritos::Pipeline::Default.new({})
    assert_includes pipeline.summary({}), 'Found 0 transactions'
  end

  def test_cetes_directo_summary_counts_movements
    pipeline = Dineritos::Pipeline::CetesDirecto.new({})
    data = { 'movements' => [{ 'type' => 'cash_in' }, { 'type' => 'interest_payment' }] }
    assert_equal 'Found 2 movements', pipeline.summary(data)
  end

  def test_fintual_summary_counts_transactions
    pipeline = Dineritos::Pipeline::Fintual.new({})
    data = { 'transactions' => [{}, {}, {}] }
    assert_equal 'Found 3 transactions', pipeline.summary(data)
  end

  def test_alpaca_skips_detailer
    pipeline = Dineritos::Pipeline::Alpaca.new({})
    refute pipeline.runs_detailer?
  end

  # An Alpaca statement spreads its movements over four tables; counting only
  # "transactions" would report 1 for a month of a dozen dividends.
  def test_alpaca_summary_counts_every_table
    pipeline = Dineritos::Pipeline::Alpaca.new({})
    data = {
      'transactions' => [alpaca_row('Trade Entry')],
      'income' => [alpaca_row('Dividends'), alpaca_row('Dividends')],
      'fees' => [{ 'trade_date' => '2025-11-01', 'net_amount' => '-1.00' }],
      'deposits_withdrawals' => [alpaca_row('Journal Entry(Cash)')]
    }
    assert_equal 'Found 5 movements', pipeline.summary(data)
  end

  # Sweep rows never reach the ledger, so counting them among the movements would
  # make the summary disagree with the file the converter writes.
  def test_alpaca_summary_reports_ignored_sweeps_separately
    pipeline = Dineritos::Pipeline::Alpaca.new({})
    data = {
      'transactions' => [alpaca_row('Trade Entry'), alpaca_row('High-Yield Cash Sweep')]
    }
    assert_equal 'Found 1 movement, 1 cash sweep ignored', pipeline.summary(data)
  end

  def test_alpaca_summary_handles_an_empty_statement
    pipeline = Dineritos::Pipeline::Alpaca.new({})
    assert_equal 'Found 0 movements', pipeline.summary({})
  end

  def test_alpaca_convert_passes_all_account_config_keys
    captured = nil
    Dineritos::Converters::Alpaca.stub(:convert, ->(**kwargs) { captured = kwargs }) do
      pipeline = Dineritos::Pipeline::Alpaca.new(
        'beancount_account' => 'Assets:Investments:Plata',
        'counterpart_account' => 'Assets:Bank',
        'dividend_account' => 'Income:Dividends:Plata',
        'interest_account' => 'Income:Interest',
        'gains_account' => 'Income:Gains:Plata',
        'fees_account' => 'Expenses:Fees:Plata',
        'payee' => 'Plata',
        'withholding_account' => 'Expenses:Taxes:Withholding:USA',
        'opening_account' => 'Equity:Opening'
      )
      pipeline.convert(json_path: '/in.json', output: '/out.beancount')
    end
    assert_equal 'Assets:Investments:Plata', captured[:account]
    assert_equal 'Assets:Bank', captured[:targets].counterpart
    assert_equal 'Income:Dividends:Plata', captured[:targets].dividend
    assert_equal 'Income:Gains:Plata', captured[:targets].gains
    assert_equal 'Expenses:Fees:Plata', captured[:targets].fees
    assert_equal 'Plata', captured[:targets].payee
    assert_equal 'Expenses:Taxes:Withholding:USA', captured[:targets].withholding
    assert_equal 'Equity:Opening', captured[:targets].opening
  end

  def test_beancount_account_pulled_from_config
    pipeline = Dineritos::Pipeline::Default.new('beancount_account' => 'Liabilities:Amex')
    assert_equal 'Liabilities:Amex', pipeline.beancount_account
  end

  def test_default_convert_delegates_to_beancount_converter
    captured = nil
    Dineritos::Converters::Default.stub(:convert, ->(**kwargs) { captured = kwargs }) do
      pipeline = Dineritos::Pipeline::Default.new('beancount_account' => 'Liabilities:Amex')
      pipeline.convert(json_path: '/in.json', output: '/out.beancount')
    end
    assert_equal '/in.json', captured[:input]
    assert_equal 'Liabilities:Amex', captured[:account]
    assert_equal '/out.beancount', captured[:output]
  end

  def test_cetes_directo_convert_passes_all_account_config_keys
    captured = nil
    Dineritos::Converters::CetesDirecto.stub(:convert, ->(**kwargs) { captured = kwargs }) do
      pipeline = Dineritos::Pipeline::CetesDirecto.new(
        'beancount_account' => 'Assets:Cetes',
        'counterpart_account' => 'Assets:Bank',
        'interest_account' => 'Income:Interest',
        'tax_account' => 'Expenses:Tax',
        'gains_account' => 'Income:Gains'
      )
      pipeline.convert(json_path: '/in.json', output: '/out.beancount')
    end
    assert_equal 'Assets:Cetes', captured[:account]
    assert_equal 'Assets:Bank', captured[:targets].counterpart
    assert_equal 'Income:Interest', captured[:targets].interest
    assert_equal 'Expenses:Tax', captured[:targets].tax
    assert_equal 'Income:Gains', captured[:targets].gains
  end

  def test_cetes_directo_convert_uses_default_gains_account
    captured = nil
    Dineritos::Converters::CetesDirecto.stub(:convert, ->(**kwargs) { captured = kwargs }) do
      pipeline = Dineritos::Pipeline::CetesDirecto.new('beancount_account' => 'Assets:Cetes')
      pipeline.convert(json_path: '/in.json', output: '/out.beancount')
    end
    assert_equal Dineritos::Converters::AccountTargets::DEFAULT_GAINS, captured[:targets].gains
  end

  def test_fintual_convert_passes_all_account_config_keys
    captured = nil
    Dineritos::Converters::Fintual.stub(:convert, ->(**kwargs) { captured = kwargs }) do
      pipeline = Dineritos::Pipeline::Fintual.new(
        'beancount_account' => 'Assets:Fintual',
        'counterpart_account' => 'Assets:Bank',
        'dividend_account' => 'Income:Dividend',
        'interest_account' => 'Income:Interest',
        'gains_account' => 'Income:Gains'
      )
      pipeline.convert(json_path: '/in.json', output: '/out.beancount')
    end
    assert_equal 'Assets:Fintual', captured[:account]
    assert_equal 'Assets:Bank', captured[:targets].counterpart
    assert_equal 'Income:Dividend', captured[:targets].dividend
    assert_equal 'Income:Interest', captured[:targets].interest
    assert_equal 'Income:Gains', captured[:targets].gains
  end

  def test_fintual_convert_uses_default_gains_account
    captured = nil
    Dineritos::Converters::Fintual.stub(:convert, ->(**kwargs) { captured = kwargs }) do
      pipeline = Dineritos::Pipeline::Fintual.new('beancount_account' => 'Assets:Fintual')
      pipeline.convert(json_path: '/in.json', output: '/out.beancount')
    end
    assert_equal Dineritos::Converters::AccountTargets::DEFAULT_GAINS, captured[:targets].gains
  end

  # --- validate! ---------------------------------------------------------

  def test_validate_rejects_a_payload_that_is_not_an_object
    error = assert_raises(Dineritos::Pipeline::InvalidData) do
      Dineritos::Pipeline::Default.new({}).validate!([{ 'date' => '2025-08-03' }])
    end
    assert_match(/not a JSON object/, error.message)
  end

  def test_default_validate_accepts_a_complete_transaction
    assert_valid Dineritos::Pipeline::Default.new({}),
                 'transactions' => [{ 'date' => '2025-08-03', 'description' => 'X', 'amount' => -10 }]
  end

  def test_default_validate_names_the_row_and_the_missing_key
    error = assert_raises(Dineritos::Pipeline::InvalidData) do
      Dineritos::Pipeline::Default.new({}).validate!(
        'transactions' => [{ 'date' => '2025-08-03', 'description' => 'X', 'amount' => -10 },
                           { 'date' => '2025-08-04', 'description' => 'Y' }]
      )
    end
    assert_equal 'transactions[1] lacks amount', error.message
  end

  def test_cetes_directo_validate_accepts_a_movement
    assert_valid Dineritos::Pipeline::CetesDirecto.new({}),
                 'movements' => [{ 'movement_type' => 'cash_in', 'settlement_date' => '2025-08-03',
                                   'cash_inflow' => '100' }]
  end

  # Either date will do: the converter prefers settlement_date and falls back.
  def test_cetes_directo_validate_accepts_a_movement_with_only_a_trade_date
    assert_valid Dineritos::Pipeline::CetesDirecto.new({}),
                 'movements' => [{ 'movement_type' => 'cash_out', 'trade_date' => '2025-08-03' }]
  end

  def test_cetes_directo_validate_requires_a_date
    error = assert_raises(Dineritos::Pipeline::InvalidData) do
      Dineritos::Pipeline::CetesDirecto.new({}).validate!('movements' => [{ 'movement_type' => 'cash_in' }])
    end
    assert_equal 'movements[0] lacks settlement_date or trade_date', error.message
  end

  def test_cetes_directo_validate_accepts_a_statement_that_reconciles
    assert_valid Dineritos::Pipeline::CetesDirecto.new({}), cetes_fixture
  end

  # The converter has no entry for it, and a dropped row breaks the balances.
  def test_cetes_directo_validate_rejects_a_movement_it_cannot_convert
    data = cetes_fixture
    data['movements'][4].merge!('movement_type' => 'other', 'description_code' => 'VENTA')

    error = assert_raises(Dineritos::Pipeline::InvalidData) { Dineritos::Pipeline::CetesDirecto.new({}).validate!(data) }
    assert_equal "movements[4] is 'other' (VENTA), which the converter does not handle", error.message
  end

  def test_cetes_directo_validate_rejects_titles_that_do_not_reach_the_closing_holdings
    data = cetes_fixture
    data['movements'][2]['titles'] = 158

    error = assert_raises(Dineritos::Pipeline::InvalidData) { Dineritos::Pipeline::CetesDirecto.new({}).validate!(data) }
    assert_equal 'the movements leave BONDDIA-PF2 at 5,788 titles, not at the 5,815 of the closing holdings',
                 error.message
  end

  def test_cetes_directo_validate_rejects_movements_that_do_not_reach_saldo_final
    data = cetes_fixture
    data['movements'][3]['cash_inflow'] = 10_081.02

    error = assert_raises(Dineritos::Pipeline::InvalidData) { Dineritos::Pipeline::CetesDirecto.new({}).validate!(data) }
    assert_equal 'the movements take the cash from 0.5 to 71.02, not to the Saldo final of 8.02', error.message
  end

  def test_fintual_validate_accepts_a_transaction
    assert_valid Dineritos::Pipeline::Fintual.new({}),
                 'transactions' => [{ 'trade_date' => '2025-08-03', 'transaction_type' => 'buy',
                                      'reported_amount' => '100' }]
  end

  # Fintual's money column is reported_amount, so a row with the default converter's
  # `amount` is not a valid Fintual row.
  def test_fintual_validate_requires_reported_amount
    error = assert_raises(Dineritos::Pipeline::InvalidData) do
      Dineritos::Pipeline::Fintual.new({}).validate!(
        'transactions' => [{ 'trade_date' => '2025-08-03', 'transaction_type' => 'buy', 'amount' => '100' }]
      )
    end
    assert_equal 'transactions[0] lacks reported_amount', error.message
  end

  def test_alpaca_validate_accepts_the_four_tables_and_the_holdings
    assert_valid Dineritos::Pipeline::Alpaca.new({}),
                 'transactions' => [alpaca_row('Trade Entry')], 'income' => [], 'fees' => [],
                 'deposits_withdrawals' => [], 'holdings' => []
  end

  def test_alpaca_validate_requires_every_table
    error = assert_raises(Dineritos::Pipeline::InvalidData) do
      Dineritos::Pipeline::Alpaca.new({}).validate!(
        'transactions' => [], 'income' => [], 'fees' => [], 'deposits_withdrawals' => []
      )
    end
    assert_equal 'holdings is not an array', error.message
  end

  private

  # Minitest has no assert_nothing_raised, and the valid cases need an assertion.
  def assert_valid(pipeline, data)
    pipeline.validate!(data)
    pass "#{pipeline.class} accepted the payload"
  end

  def cetes_fixture
    JSON.parse(File.read(fixture_path('sample_cetes_directo.json')))
  end

  def alpaca_row(entry_type)
    { 'trade_date' => '2025-11-01', 'entry_type' => entry_type, 'net_amount' => '1.00' }
  end
end

class MultiPipelineTest < Minitest::Test
  include TestHelpers

  CONFIG = {
    'beancount_account' => 'Assets:Plata:Cuenta',
    'accounts' => { 'Plata Cuenta' => 'Assets:Plata:Cuenta', 'Ahorro Flexible' => 'Assets:Plata:Ahorro' }
  }.freeze

  def test_for_returns_multi_strategy
    assert_instance_of Dineritos::Pipeline::Multi, Dineritos::Pipeline.for('converter_type' => 'multi')
  end

  def test_multi_validate_accepts_a_row_with_a_known_account
    Dineritos::Pipeline::Multi.new(CONFIG).validate!('transactions' => [row('Ahorro Flexible')])
  end

  def test_multi_validate_rejects_a_row_without_account
    error = assert_raises(Dineritos::Pipeline::InvalidData) do
      Dineritos::Pipeline::Multi.new(CONFIG).validate!('transactions' => [row(nil)])
    end
    assert_equal 'transactions[0] lacks account', error.message
  end

  def test_multi_validate_names_an_unknown_account
    error = assert_raises(Dineritos::Pipeline::InvalidData) do
      Dineritos::Pipeline::Multi.new(CONFIG).validate!('transactions' => [row('Plata Cuenta'), row('Plazo')])
    end
    assert_equal "transactions[1] account 'Plazo' is not in accounts: Plata Cuenta, Ahorro Flexible", error.message
  end

  # The labels come from accounts.yaml, so the model gets them as an enum and the
  # names of the Beancount accounts never reach the prompt.
  def test_multi_request_spec_fills_the_account_enum
    spec = { 'instructions' => 'Extract.', 'format' => { 'schema' => { 'properties' => { 'transactions' => {
      'items' => { 'properties' => { 'account' => { 'type' => 'string' } } }
    } } } } }
    filled = Dineritos::Pipeline::Multi.new(CONFIG).request_spec(spec)
    enum = filled.dig('format', 'schema', 'properties', 'transactions', 'items', 'properties', 'account', 'enum')
    assert_equal ['Plata Cuenta', 'Ahorro Flexible'], enum
    assert_nil spec.dig('format', 'schema', 'properties', 'transactions', 'items', 'properties', 'account', 'enum')
  end

  def test_multi_convert_passes_the_sources
    captured = nil
    with_multi_json([row('Plata Cuenta')]) do |json_path|
      Dineritos::Converters::Default.stub(:convert, ->(**kwargs) { captured = kwargs }) do
        Dineritos::Pipeline::Multi.new(CONFIG).convert(json_path: json_path, output: 'x.beancount')
      end
    end
    assert_equal CONFIG['accounts'], captured[:sources]
    assert_equal 'Assets:Plata:Cuenta', captured[:account]
  end

  # Both sections print an internal move. A rule that points a row at the other
  # account marks it as the one that stays, and its mirror goes, so the ledger
  # gets one transaction from Cuenta straight to Ahorro.
  def test_multi_convert_drops_the_mirror_of_an_internal_transfer
    rows = [
      row('Plata Cuenta', amount: -100, expense_account: 'Assets:Plata:Ahorro'),
      row('Plata Cuenta', amount: 1.79),
      row('Ahorro Flexible', amount: 100, expense_account: 'Assets:Plata:Cuenta'),
      row('Ahorro Flexible', amount: 100, date: '2026-08-28')
    ]
    with_multi_json(rows) do |json_path|
      output = json_path.sub('.json', '.beancount')
      Dineritos::Pipeline::Multi.new(CONFIG).convert(json_path: json_path, output: output)

      text = File.read(output)
      assert_equal 1, text.scan('Assets:Plata:Cuenta  -100.00 MXN').size
      refute_includes text, 'Assets:Plata:Ahorro  100.00 MXN\n  Assets:Plata:Cuenta'
      assert_includes text, '2026-08-28 * "Rendimientos"'
      assert_equal 3, JSON.parse(File.read(json_path))['transactions'].size
    end
  end

  def test_multi_convert_keeps_a_row_that_only_looks_like_a_mirror
    rows = [
      row('Plata Cuenta', amount: -100, expense_account: 'Assets:Plata:Ahorro'),
      row('Ahorro Flexible', amount: 100, date: '2026-08-26'),
      row('Ahorro Flexible', amount: 50)
    ]
    with_multi_json(rows) do |json_path|
      Dineritos::Pipeline::Multi.new(CONFIG).convert(json_path: json_path, output: json_path.sub('.json', '.beancount'))
      assert_equal 3, JSON.parse(File.read(json_path))['transactions'].size
    end
  end

  private

  def row(account, amount: 1733.28, date: '2026-08-25', expense_account: nil)
    { 'date' => date, 'description' => 'Rendimientos', 'amount' => amount, 'account' => account,
      'expense_account' => expense_account }.compact
  end

  def with_multi_json(rows)
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), '')
      json_path = Dineritos::Config.statement_path('Plata Banco', '2608', 'json')
      FileUtils.mkdir_p(File.dirname(json_path))
      File.write(json_path, JSON.generate('transactions' => rows))
      yield json_path
    end
  end
end
