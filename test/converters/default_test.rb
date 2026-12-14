# frozen_string_literal: true

require 'test_helper'

class DefaultConverterTest < Minitest::Test
  include TestHelpers

  def test_converts_transactions_to_beancount
    with_temp_dir do |dir|
      output_path = File.join(dir, 'output.beancount')

      Frijolero::Converters::Default.convert(
        input: fixture_path('sample_transactions.json'),
        account: 'Liabilities:Amex',
        output: output_path
      )

      content = File.read(output_path)

      # Check first transaction
      assert_includes content, '2025-01-15 * "AMAZON WEB SERVICES"'
      assert_includes content, 'Liabilities:Amex  -50.00 MXN'
      assert_includes content, 'Expenses:FIXME'
    end
  end

  def test_uses_transaction_expense_account_when_provided
    with_temp_dir do |dir|
      json_content = {
        'transactions' => [
          {
            'date' => '2025-01-15',
            'description' => 'COFFEE',
            'amount' => -5.0,
            'currency' => 'MXN',
            'expense_account' => 'Expenses:Food:Coffee'
          }
        ]
      }

      json_path = File.join(dir, 'test.json')
      File.write(json_path, JSON.generate(json_content))

      output_path = File.join(dir, 'output.beancount')
      Frijolero::Converters::Default.convert(
        input: json_path,
        account: 'Liabilities:Amex',
        output: output_path
      )

      content = File.read(output_path)
      assert_includes content, 'Expenses:Food:Coffee'
      refute_includes content, 'Expenses:FIXME'
    end
  end

  def test_formats_payee_and_narration
    with_temp_dir do |dir|
      json_content = {
        'transactions' => [
          {
            'date' => '2025-01-15',
            'description' => 'STARBUCKS REFORMA',
            'payee' => 'Starbucks',
            'narration' => 'Coffee',
            'amount' => -85.0,
            'currency' => 'MXN'
          }
        ]
      }

      json_path = File.join(dir, 'test.json')
      File.write(json_path, JSON.generate(json_content))

      output_path = File.join(dir, 'output.beancount')
      Frijolero::Converters::Default.convert(
        input: json_path,
        account: 'Liabilities:Amex',
        output: output_path
      )

      content = File.read(output_path)
      assert_includes content, '2025-01-15 * "Starbucks" "Coffee"'
      assert_includes content, 'source_desc: "STARBUCKS REFORMA"'
    end
  end

  def test_escapes_quotes_and_backslashes
    with_temp_dir do |dir|
      rows = [
        { 'date' => '2026-11-03', 'description' => 'AMAZON MONITOR 27" LG', 'amount' => -4599.0 },
        { 'date' => '2026-11-04', 'description' => 'ABARROTES "EL GUERO" C\\V', 'amount' => -120.5,
          'payee' => 'Abarrotes "El Güero"', 'narration' => 'Despensa' }
      ]
      json_path = File.join(dir, 'test.json')
      File.write(json_path, JSON.generate('transactions' => rows))
      output_path = File.join(dir, 'output.beancount')

      Frijolero::Converters::Default.convert(input: json_path, account: 'Liabilities:Amex', output: output_path)

      content = File.read(output_path)
      assert_includes content, '2026-11-03 * "AMAZON MONITOR 27\" LG"'
      assert_includes content, '2026-11-04 * "Abarrotes \"El Güero\"" "Despensa"'
      assert_includes content, 'source_desc: "ABARROTES \"EL GUERO\" C\\\\V"'

      blocks = Frijolero::Beancount::Parser.parse(output_path).select { |block| block[:type] == :transaction }
      first, second = blocks.map { |block| Frijolero::Beancount::Transaction.new(block) }
      assert_equal 'AMAZON MONITOR 27" LG', first.narration
      assert_equal ['Abarrotes "El Güero"', 'Despensa', 'ABARROTES "EL GUERO" C\\V'],
                   [second.payee, second.narration, second.description]
    end
  end

  def test_raises_without_account
    assert_raises ArgumentError do
      Frijolero::Converters::Default.new(input: 'test.json', account: nil)
    end
  end
end

class DefaultConverterSourcesTest < Minitest::Test
  include TestHelpers

  # A multi-account statement: each row names the section it came from, and
  # `sources` maps that name to the account the money moves in.
  def test_posts_each_row_from_its_own_source_account
    with_temp_dir do |dir|
      json_path = File.join(dir, 'test.json')
      rows = [
        { 'date' => '2026-08-25', 'description' => 'Cashback', 'amount' => 1.79, 'account' => 'Plata Cuenta' },
        { 'date' => '2026-09-10', 'description' => 'Rendimientos', 'amount' => 1733.28,
          'account' => 'Ahorro Flexible' },
        { 'date' => '2026-09-10', 'description' => 'Sin sección', 'amount' => -1.0 }
      ]
      File.write(json_path, JSON.generate('transactions' => rows))
      output_path = File.join(dir, 'output.beancount')

      Frijolero::Converters::Default.convert(
        input: json_path, account: 'Assets:Plata:Cuenta', output: output_path,
        sources: { 'Plata Cuenta' => 'Assets:Plata:Cuenta', 'Ahorro Flexible' => 'Assets:Plata:Ahorro' }
      )

      content = File.read(output_path)
      assert_includes content, 'Assets:Plata:Cuenta  1.79 MXN'
      assert_includes content, 'Assets:Plata:Ahorro  1,733.28 MXN'
      assert_includes content, 'Assets:Plata:Cuenta  -1.00 MXN'
    end
  end
end
