# frozen_string_literal: true

require 'test_helper'

class CategoriesTest < Minitest::Test
  include TestHelpers

  def test_account_writes_a_name_as_beancount_takes_it
    { 'Súper' => 'Súper', 'Luz, agua y gas' => 'Luz-agua-y-gas', ' óperas: 2026! ' => 'Óperas-2026',
      "Su\u0301per" => 'Súper', "a\n2026-01-01 open X" => 'A-2026-01-01-open-X' }.each do |name, leaf|
      assert_equal "Expenses:#{leaf}", Dineritos::Categories.account('Expenses', name)
    end
    ['', '!!', '3 veces', "\xff"].each do |name|
      refute_match Dineritos::NewAccount::BEANCOUNT_ACCOUNT, Dineritos::Categories.account('Expenses', name)
    end
  end

  def test_missing_until_the_ledger_opens_one
    with_ledger_dir do |dir|
      main = File.join(dir, 'main.beancount')

      refute_predicate Dineritos::Categories, :missing?, 'a ledger with no main file'
      FileUtils.cp(File.join(Dineritos::NewLedger::TEMPLATE, 'main.beancount'), main)

      assert_predicate Dineritos::Categories, :missing?
      File.write(main, "2000-01-01 open Income:Sueldo\n", mode: 'a')

      refute_predicate Dineritos::Categories, :missing?
      File.write(main, %(include "../../../fuera.beancount"\n))

      refute_predicate Dineritos::Categories, :missing?, 'a ledger that rledger must not read'
    end
  end
end
