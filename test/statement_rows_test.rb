# frozen_string_literal: true

require 'test_helper'

class StatementRowsTest < Minitest::Test
  include TestHelpers

  CONFIG = { 'beancount_account' => 'Liabilities:Amex' }.freeze

  def test_a_row_carries_its_transactions_header_line
    with_temp_dir do |dir|
      path = File.join(dir, 'sample.beancount')
      File.write(path, <<~BEANCOUNT)
        2025-08-01 * "OXXO"
          Liabilities:Amex  -100.00 MXN
          Expenses:Food

        2025-08-02 * "UBER"
          Liabilities:Amex  -50.00 MXN
          Expenses:FIXME
      BEANCOUNT

      rows = Dineritos::StatementRows.read(path, CONFIG)

      assert_equal([1, 5], rows.map { |row| row[:line] })
    end
  end

  # Ver shows what each account of a split takes. The parts add up to the row's amount.
  def test_a_split_row_has_the_share_of_each_account_in_the_sign_of_the_row
    with_temp_dir do |dir|
      path = File.join(dir, 'sample.beancount')
      File.write(path, <<~BEANCOUNT)
        2025-08-01 * "FARMACIA"
          Liabilities:Amex  -850.00 MXN
          Expenses:Salud  520.00 MXN
          Assets:Por-cobrar:Ana  330.00 MXN

        2025-08-02 * "FARMACIA"
          Liabilities:Amex  -850.00 MXN
          Expenses:FIXME
          Assets:Por-cobrar:Ana  330.00 MXN

        2025-08-03 * "VIAJE"
          Liabilities:Amex  -850.00 MXN
          Expenses:Viajes  40.00 USD @ 17.00 MXN
          Expenses:FIXME

        2025-08-04 * "OXXO"
          Liabilities:Amex  -100.00 MXN
          Expenses:Food
      BEANCOUNT

      rows = Dineritos::StatementRows.read(path, CONFIG)

      split = [BigDecimal('-520'), BigDecimal('-330')]
      assert_equal([split, split, [nil, nil], nil], rows.map { |row| row[:shares] })
      refute rows.last.key?(:shares)
    end
  end

  # Ver lists each posting of the classification with its amount, in the sign of the file. A
  # posting that the file leaves with no amount takes the rest, and nothing when it cannot be known.
  def test_a_row_has_each_other_posting_with_its_amount
    with_temp_dir do |dir|
      path = File.join(dir, 'sample.beancount')
      File.write(path, <<~BEANCOUNT)
        2025-08-02 * "FARMACIA"
          Liabilities:Amex  -850.00 MXN
          Expenses:FIXME
          Assets:Por-cobrar:Ana  330.00 MXN

        2025-08-03 * "VIAJE"
          Liabilities:Amex  -850.00 MXN
          Expenses:Viajes  40.00 USD @ 17.00 MXN
          Expenses:FIXME
      BEANCOUNT

      split, foreign = Dineritos::StatementRows.read(path, CONFIG)

      assert_equal([{ account: 'Expenses:FIXME', amount: BigDecimal('520'), currency: 'MXN' },
                    { account: 'Assets:Por-cobrar:Ana', amount: BigDecimal('330'), currency: 'MXN' }], split[:postings])
      assert_equal([{ account: 'Expenses:Viajes', amount: BigDecimal('40'), currency: 'USD' },
                    { account: 'Expenses:FIXME', amount: nil, currency: 'MXN' }], foreign[:postings])
    end
  end

  # The page names the one account of a statement, so a row names its source only when it is
  # another: a section of a Multi, or the first posting of a row that never touches the account.
  def test_a_row_names_its_source_only_when_the_statement_has_another_account
    with_temp_dir do |dir|
      path = File.join(dir, 'sample.beancount')
      File.write(path, <<~BEANCOUNT)
        2025-08-01 * "OXXO"
          Liabilities:Amex  -100.00 MXN
          Expenses:Food

        2025-08-02 * "A MANO"
          Assets:BBVA  -50.00 MXN
          Expenses:Food
      BEANCOUNT

      assert_equal([nil, 'Assets:BBVA'], Dineritos::StatementRows.read(path, CONFIG).map { |row| row[:source] })
      multi = CONFIG.merge('accounts' => { 'Amex' => 'Liabilities:Amex', 'Débito' => 'Assets:BBVA' })
      assert_equal(%w[Liabilities:Amex Assets:BBVA],
                   Dineritos::StatementRows.read(path, multi).map { |row| row[:source] })
    end
  end
end
