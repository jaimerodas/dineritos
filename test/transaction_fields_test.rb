# frozen_string_literal: true

require 'test_helper'

class TransactionFieldsTest < Minitest::Test
  TransactionFields = Dineritos::TransactionFields

  PASE = <<~BEANCOUNT
    2026-08-01 * "PASE" "PASE ENT S JERONIMO"
      Liabilities:Amex-Platinum  -44.51 MXN
      Expenses:Transportation:Tolls
  BEANCOUNT

  UBER = <<~BEANCOUNT
    2026-08-01 ! "Uber" "Uber Eats"
      source_desc: "UBER EATS HTTPS://HELP.UB"
      Liabilities:Amex-Platinum  -500.58 MXN
      Expenses:Food:Delivery
  BEANCOUNT

  def test_of_a_transaction_gives_its_header_and_each_posting_by_line
    assert_equal({ flag: '!', payee: 'Uber', narration: 'Uber Eats', description: 'UBER EATS HTTPS://HELP.UB',
                   source_desc: true,
                   postings: [{ index: 2, account: 'Liabilities:Amex-Platinum', rest: '-500.58 MXN',
                                amount: '-500.58', currency: 'MXN' },
                              { index: 3, account: 'Expenses:Food:Delivery', rest: '',
                                amount: '500.58', currency: 'MXN' }] }, TransactionFields.of(UBER))
    refute TransactionFields.of(PASE)[:source_desc]
  end

  def test_of_is_nil_for_a_directive_that_is_not_a_transaction
    ['2026-08-02 balance Liabilities:Amex-Platinum  -545.09 MXN', '2026-08-02 event "location" "CDMX"',
     '2026-08-02 query "cash" "SELECT 1"', '2026-08-02 * "a" "b" "c"'].each do |line|
      assert_nil TransactionFields.of("#{line}\n"), line
    end
  end

  def test_apply_keeps_the_narration_it_replaces_in_source_desc_and_changes_the_account_by_line
    text = TransactionFields.apply(PASE, payee: 'Pase', narration: 'Caseta',
                                         accounts: { '2' => 'Expenses:Transportation:Casetas' })

    assert_equal <<~BEANCOUNT, text
      2026-08-01 * "Pase" "Caseta"
        source_desc: "PASE ENT S JERONIMO"
        Liabilities:Amex-Platinum  -44.51 MXN
        Expenses:Transportation:Casetas
    BEANCOUNT
  end

  def test_apply_keeps_the_first_source_desc
    text = TransactionFields.apply(UBER, payee: 'Uber', narration: 'Cena', accounts: {})

    assert_equal [%(2026-08-01 ! "Uber" "Cena"\n), %(  source_desc: "UBER EATS HTTPS://HELP.UB"\n)], text.lines[0..1]
  end

  def test_apply_of_the_fields_as_they_were_or_an_empty_account_leaves_the_text_alone
    accounts = { '1' => 'Liabilities:Amex-Platinum', '2' => ' ' }
    text = TransactionFields.apply(PASE.gsub("\n", "\r\n"), payee: 'PASE', narration: 'PASE ENT S JERONIMO',
                                                            accounts: accounts)

    assert_equal PASE, text
  end

  def test_apply_removes_a_cleared_payee
    text = TransactionFields.apply(PASE, payee: '', narration: 'PASE ENT S JERONIMO', accounts: {})

    assert_equal %(2026-08-01 * "PASE ENT S JERONIMO"\n), text.lines.first
  end

  # A posting with a cost has no amount to divide, so the dialog offers no split of it.
  def test_of_gives_no_amount_for_a_posting_that_cannot_be_split
    postings = TransactionFields.of(<<~BEANCOUNT)[:postings]
      2026-08-01 * "Compra"
        Assets:Broker:VOO  2 VOO {500.00 USD}
        Assets:Broker:Cash  -1,000.00 USD
    BEANCOUNT

    assert_equal [{ index: 1, account: 'Assets:Broker:VOO', rest: '2 VOO {500.00 USD}' },
                  { index: 2, account: 'Assets:Broker:Cash', rest: '-1,000.00 USD', amount: '-1000.0',
                    currency: 'USD' }], postings
  end

  # The parts go under their posting in the order of the form, with the account that the form renamed.
  def test_apply_splits_a_posting_into_the_parts_of_the_form
    text = TransactionFields.apply(PASE, payee: 'PASE', narration: 'Casetas', accounts: { '2' => 'Expenses:Autos' },
                                         splits: { '2' => [{ 'account' => 'Assets:Por-cobrar:Ana', 'amount' => '10' },
                                                           { 'account' => '', 'amount' => ' ' },
                                                           { 'account' => 'Expenses:Trabajo', 'amount' => '4.51' }] })

    assert_equal <<~BEANCOUNT, text
      2026-08-01 * "PASE" "Casetas"
        source_desc: "PASE ENT S JERONIMO"
        Liabilities:Amex-Platinum  -44.51 MXN
        Expenses:Autos  30.00 MXN
        Assets:Por-cobrar:Ana  10.00 MXN
        Expenses:Trabajo  4.51 MXN
    BEANCOUNT
  end

  def test_apply_raises_for_a_part_that_cannot_be_written
    error = assert_raises(Dineritos::Beancount::Transaction::SplitError) do
      TransactionFields.apply(PASE, payee: 'PASE', narration: 'PASE ENT S JERONIMO', accounts: {},
                                    splits: { '2' => [{ 'account' => 'Expenses:Trabajo', 'amount' => '44.51' }] })
    end

    assert_equal 'El monto de la parte debe ser mayor que cero y menor que 44.51 MXN', error.message
  end
end
