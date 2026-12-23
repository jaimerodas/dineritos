# frozen_string_literal: true

require 'test_helper'

class BeancountTransactionTest < Minitest::Test
  include TestHelpers

  FIXME = 'Expenses:FIXME'

  # Parses `text` the way the real pipeline does and wraps its first transaction.
  def transaction_for(text)
    with_temp_dir do |dir|
      path = File.join(dir, 'sample.beancount')
      File.write(path, text)
      block = Dineritos::Beancount::Parser.parse(path).find { |b| b[:type] == :transaction }
      return Dineritos::Beancount::Transaction.new(block)
    end
  end

  # Renders a transaction back to text, exactly as BeancountDetailer writes it.
  def render(transaction)
    transaction.block[:lines].join
  end

  def undetailed
    transaction_for(<<~BEANCOUNT)
      2026-01-16 * "HIPER LUMEN DEL VALLE | Tarjeta adicional ****8549"
        Liabilities:BBVA  -800.00 MXN
        Expenses:FIXME

    BEANCOUNT
  end

  def detailed
    transaction_for(<<~BEANCOUNT)
      2025-01-15 * "Amazon" "AWS"
        source_desc: "AMAZON WEB SERVICES"
        Liabilities:Amex  -50.00 USD
        Expenses:Subscriptions

    BEANCOUNT
  end

  # --- parsing -------------------------------------------------------------

  def test_reads_the_flag_and_keeps_a_flagged_transaction
    tx = transaction_for(<<~BEANCOUNT)
      2026-01-16 ! "Pendiente"
        Liabilities:BBVA  -800.00 MXN
        Expenses:FIXME

    BEANCOUNT

    assert_predicate tx, :parsed?
    assert_equal '!', tx.flag
    assert_equal '*', undetailed.flag
  end

  def test_postings_carry_their_currency
    postings = detailed.postings

    assert_equal 'USD', postings[0][:currency]
    assert_nil postings[1][:currency]
  end

  def test_reads_narration_from_a_single_string_header
    tx = undetailed

    assert_predicate tx, :parsed?
    assert_nil tx.payee
    assert_equal 'HIPER LUMEN DEL VALLE | Tarjeta adicional ****8549', tx.narration
  end

  def test_reads_payee_and_narration_from_a_two_string_header
    tx = detailed

    assert_equal 'Amazon', tx.payee
    assert_equal 'AWS', tx.narration
  end

  def test_reads_metadata
    assert_equal({ 'source_desc' => 'AMAZON WEB SERVICES' }, detailed.metadata)
  end

  def test_description_falls_back_to_narration_when_there_is_no_source_desc
    assert_equal 'HIPER LUMEN DEL VALLE | Tarjeta adicional ****8549', undetailed.description
  end

  def test_description_prefers_source_desc_over_narration
    assert_equal 'AMAZON WEB SERVICES', detailed.description
  end

  def test_reads_the_amount_of_the_first_posting_that_carries_one
    assert_equal BigDecimal('-800'), undetailed.amount
  end

  def test_reads_a_thousands_separated_amount
    tx = transaction_for(<<~BEANCOUNT)
      2026-01-07 * "BMOVIL.PAGO TDC"
        Liabilities:BBVA  23,961.07 MXN
        Expenses:FIXME

    BEANCOUNT

    assert_equal BigDecimal('23961.07'), tx.amount
  end

  def test_finds_postings_by_account
    indexes = undetailed.postings_to(FIXME).map { |p| p[:index] }

    assert_equal [2], indexes
    assert_empty detailed.postings_to(FIXME)
  end

  def test_unescapes_quotes_in_the_narration
    tx = transaction_for(<<~'BEANCOUNT')
      2026-01-16 * "REST \"EL FOGON\""
        Liabilities:BBVA  -800.00 MXN
        Expenses:FIXME

    BEANCOUNT

    assert_equal 'REST "EL FOGON"', tx.narration
  end

  # Beancount interprets \n \t \r \" \\ and drops the backslash on anything else
  # ("A\BB" reads as "ABB"). Round-tripping has to mean the same thing after.
  def test_round_trips_the_escapes_beancount_interprets
    { 'A\tB' => "A\tB", 'A\nB' => "A\nB", 'A\"B' => 'A"B', 'A\\\\B' => 'A\\B' }.each do |on_disk, value|
      tx = transaction_for(%(2026-01-16 * "#{on_disk}"\n  Liabilities:BBVA  -1.00 MXN\n  Expenses:FIXME\n))

      assert_equal value, tx.narration, "reading #{on_disk}"

      tx.apply(payee: 'P', posting_index: 2, account: 'Expenses:X')

      assert_includes render(tx), %("P" "#{on_disk}"), "writing #{on_disk} back"
    end
  end

  def test_normalizes_an_escape_beancount_would_have_discarded_anyway
    tx = transaction_for(%(2026-01-16 * "PAGO A\\B TIENDA"\n  Liabilities:BBVA  -1.00 MXN\n  Expenses:FIXME\n))

    assert_equal 'PAGO AB TIENDA', tx.narration
  end

  def test_reads_the_amount_of_a_posting_with_a_non_ascii_account_name
    tx = transaction_for(<<~BEANCOUNT)
      2026-01-16 * "CAFE"
        Liabilities:Café  -800.00 MXN
        Expenses:FIXME
    BEANCOUNT

    assert_equal BigDecimal('-800'), tx.amount
  end

  def test_rejects_a_header_it_cannot_parse_unambiguously
    # An unescaped quote inside the narration: the converter never escapes, so
    # this is what an ill-behaved description looks like on disk.
    tx = transaction_for(<<~BEANCOUNT)
      2026-01-16 * "REST "EL FOGON" DEL VALLE"
        Liabilities:BBVA  -800.00 MXN
        Expenses:FIXME

    BEANCOUNT

    refute_predicate tx, :parsed?
  end

  def test_keeps_tags_and_links_out_of_the_narration
    tx = transaction_for(<<~BEANCOUNT)
      2026-01-16 * "Comida" "Cena" #viaje ^recibo-1
        Liabilities:BBVA  -800.00 MXN
        Expenses:FIXME

    BEANCOUNT

    assert_predicate tx, :parsed?
    assert_equal 'Cena', tx.narration
  end

  # --- applying ------------------------------------------------------------

  def test_apply_rewrites_the_payee_and_the_targeted_posting
    tx = undetailed
    tx.apply(payee: 'Hiper Lumen', account: 'Expenses:Food:Groceries', posting_index: 2)

    assert_equal <<~BEANCOUNT, render(tx)
      2026-01-16 * "Hiper Lumen" "HIPER LUMEN DEL VALLE | Tarjeta adicional ****8549"
        Liabilities:BBVA  -800.00 MXN
        Expenses:Food:Groceries

    BEANCOUNT
  end

  def test_apply_records_the_original_description_when_a_rule_supplies_a_narration
    tx = undetailed
    tx.apply(payee: 'Hiper Lumen', narration: 'Despensa', account: 'Expenses:Food:Groceries', posting_index: 2)

    assert_equal <<~BEANCOUNT, render(tx)
      2026-01-16 * "Hiper Lumen" "Despensa"
        source_desc: "HIPER LUMEN DEL VALLE | Tarjeta adicional ****8549"
        Liabilities:BBVA  -800.00 MXN
        Expenses:Food:Groceries

    BEANCOUNT
  end

  def test_apply_output_matches_what_the_json_converter_would_have_produced
    # No trailing blank line here: Converters::Default does not emit one, so
    # this compares the rendering alone.
    tx = transaction_for(<<~BEANCOUNT)
      2026-01-16 * "HIPER LUMEN DEL VALLE | Tarjeta adicional ****8549"
        Liabilities:BBVA  -800.00 MXN
        Expenses:FIXME
    BEANCOUNT
    tx.apply(payee: 'Hiper Lumen', narration: 'Despensa', account: 'Expenses:Food:Groceries', posting_index: 2)

    from_json = convert_json(
      'date' => '2026-01-16',
      'description' => 'HIPER LUMEN DEL VALLE | Tarjeta adicional ****8549',
      'payee' => 'Hiper Lumen',
      'narration' => 'Despensa',
      'amount' => -800.0,
      'expense_account' => 'Expenses:Food:Groceries'
    )

    assert_equal from_json, render(tx)
  end

  def test_apply_with_an_empty_payee_removes_it_and_an_empty_narration_stays
    tx = detailed
    tx.apply(payee: '')

    assert_equal %(2025-01-15 * "AWS"\n), render(tx).lines.first

    tx.apply(payee: 'Amazon', narration: '')

    assert_equal %(2025-01-15 * "Amazon" ""\n), render(tx).lines.first
  end

  def test_apply_does_not_duplicate_an_existing_source_desc
    tx = detailed
    tx.apply(narration: 'Amazon Web Services')

    assert_equal 1, render(tx).scan('source_desc:').size
    assert_includes render(tx), 'source_desc: "AMAZON WEB SERVICES"'
  end

  def test_apply_preserves_hand_added_metadata_postings_and_comments
    tx = transaction_for(<<~BEANCOUNT)
      2026-01-16 * "HIPER LUMEN DEL VALLE"
        note: "revisar"
        ; comentario a mano
        Liabilities:BBVA  -800.00 MXN
        Expenses:FIXME
        Expenses:Otros  -0.00 MXN

    BEANCOUNT

    tx.apply(payee: 'Hiper Lumen', account: 'Expenses:Food:Groceries', posting_index: 4)

    assert_equal <<~BEANCOUNT, render(tx)
      2026-01-16 * "Hiper Lumen" "HIPER LUMEN DEL VALLE"
        note: "revisar"
        ; comentario a mano
        Liabilities:BBVA  -800.00 MXN
        Expenses:Food:Groceries
        Expenses:Otros  -0.00 MXN

    BEANCOUNT
  end

  def test_apply_escapes_quotes_it_writes_back
    tx = undetailed
    tx.apply(payee: 'Rest "El Fogon"', posting_index: 2, account: 'Expenses:Food')

    assert_includes render(tx), '* "Rest \"El Fogon\"" "HIPER LUMEN'
    assert_equal 'Rest "El Fogon"', transaction_for(render(tx)).payee
  end

  def test_apply_leaves_the_flag_alone
    tx = undetailed
    tx.apply(account: 'Expenses:Food', posting_index: 2)

    assert_match(/\A2026-01-16 \* /, render(tx))
  end

  SplitError = Dineritos::Beancount::Transaction::SplitError

  # The posting that a statement leaves without an amount takes what the others leave out.
  def test_split_takes_a_part_from_a_posting_without_an_amount_and_writes_both
    transaction = undetailed
    transaction.split(2, 'Assets:Por-cobrar:Sobrina', '330.5')

    assert_equal <<~BEANCOUNT, render(transaction)
      2026-01-16 * "HIPER LUMEN DEL VALLE | Tarjeta adicional ****8549"
        Liabilities:BBVA  -800.00 MXN
        Expenses:FIXME  469.50 MXN
        Assets:Por-cobrar:Sobrina  330.50 MXN

    BEANCOUNT
    assert_equal(%w[Liabilities:BBVA Expenses:FIXME Assets:Por-cobrar:Sobrina],
                 transaction.postings.map { |p| p[:account] })
  end

  def test_split_keeps_the_sign_of_the_posting_and_groups_thousands
    transaction = transaction_for(<<~BEANCOUNT)
      2026-01-30 * "NOMINA"
        Assets:BBVA  50,000.00 MXN
        Income:Salary  -50,000.00 MXN
    BEANCOUNT
    transaction.split(2, 'Assets:Por-cobrar:Trabajo', '3,000')
    transaction.split(2, 'Income:Bonus', BigDecimal('1500'))

    assert_equal <<~BEANCOUNT, render(transaction)
      2026-01-30 * "NOMINA"
        Assets:BBVA  50,000.00 MXN
        Income:Salary  -45,500.00 MXN
        Income:Bonus  -1,500.00 MXN
        Assets:Por-cobrar:Trabajo  -3,000.00 MXN
    BEANCOUNT
  end

  def test_split_refuses_an_amount_that_is_not_inside_the_posting
    ['0', '-5', '800', '800.01', 'abc', ''].each do |amount|
      transaction = undetailed
      before = render(transaction)

      error = assert_raises(SplitError) { transaction.split(2, 'Expenses:Casa', amount) }
      assert_equal before, render(transaction)
      assert_match(/monto/i, error.message)
    end
    assert_equal 'El monto de la parte debe ser mayor que cero y menor que 800.00 MXN',
                 assert_raises(SplitError) { undetailed.split(2, 'Expenses:Casa', '800') }.message
  end

  def test_split_refuses_a_part_without_an_account_or_with_a_name_that_is_not_one
    ['', 'casa', "Expenses:Casa\n  Assets:Otra"].each do |account|
      assert_equal 'Falta la cuenta de la parte',
                   assert_raises(SplitError) { undetailed.split(2, account, '10') }.message
    end
  end

  # A cost, a price or a comment is more than an amount: that split is a hand edit.
  def test_split_refuses_a_posting_that_is_more_than_an_amount
    transaction = transaction_for(<<~BEANCOUNT)
      2026-01-30 * "COMPRA"
        Assets:Broker:Cash  -1,000.00 USD @ 17.50 MXN
        Assets:Broker:VOO  2 VOO {500.00 USD}
        Expenses:Fees  5.00 USD ; comisión
        Expenses:FIXME
    BEANCOUNT

    [1, 2, 3, 4, 9].each do |index|
      assert_nil transaction.divisible(index)
      assert_equal 'Esta partida no se puede dividir',
                   assert_raises(SplitError) { transaction.split(index, 'Expenses:Casa', '1') }.message
    end
  end

  # MetaSegura: pesos leave the bank, and the account takes only dollars.
  def test_exchange_writes_the_amount_in_the_other_currency_for_the_same_total
    transaction = undetailed
    transaction.exchange(2, 'Assets:Meta', ' 1,052.625 ', 'USD')

    assert_equal "  Assets:Meta  1,052.625 USD @@ 800.00 MXN\n", transaction.block[:lines][2]

    transaction = undetailed
    transaction.exchange(1, 'Assets:Meta', '40', 'USD')

    assert_equal "  Assets:Meta  -40.00 USD @@ 800.00 MXN\n", transaction.block[:lines][1]
  end

  def test_exchange_leaves_a_posting_in_that_currency_alone
    transaction = undetailed
    before = render(transaction)
    transaction.exchange(2, 'Assets:Meta', '', 'MXN')

    assert_equal before, render(transaction)
  end

  # 366,15 would be 36,615 without its comma.
  def test_exchange_refuses_an_amount_that_is_missing_or_not_a_number
    assert_equal 'La cuenta Assets:Meta solo acepta USD: falta el monto en USD',
                 assert_raises(SplitError) { undetailed.exchange(2, 'Assets:Meta', ' ', 'USD') }.message
    ['0', '-5', 'abc', '366,15', 'Infinity', '1e3', ['5']].each do |amount|
      assert_equal 'El monto en USD debe ser un número mayor que cero, como 1,052.62',
                   assert_raises(SplitError) { undetailed.exchange(2, 'Assets:Meta', amount, 'USD') }.message
    end
  end

  def test_divisible_is_the_amount_of_the_posting_written_or_left_out
    assert_equal [BigDecimal('-800'), 'MXN'], undetailed.divisible(1)
    assert_equal [BigDecimal('800'), 'MXN'], undetailed.divisible(2)
  end

  def test_annotate_adds_a_line_of_metadata_under_the_header_with_the_indent_of_the_body
    tx = transaction_for(%(2026-10-05 * "Amazon" ""\n    source_desc: "AMAZON MX"\n    Liabilities:Amex  -1.00 MXN\n))

    tx.annotate('cfdi', 'a "b"')

    assert_equal %(    cfdi: "a \\"b\\""\n), tx.block[:lines][1]
    assert_equal 'a "b"', tx.metadata['cfdi']
    assert_equal 'AMAZON MX', tx.description
    assert_equal 3, tx.postings.first[:index], 'the postings moved down'
  end

  private

  def convert_json(transaction)
    with_temp_dir do |dir|
      input = File.join(dir, 'in.json')
      output = File.join(dir, 'out.beancount')
      File.write(input, JSON.generate('transactions' => [transaction]))
      Dineritos::Converters::Default.convert(input: input, account: 'Liabilities:BBVA', output: output)
      return File.read(output)
    end
  end
end
