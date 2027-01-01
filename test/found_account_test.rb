# frozen_string_literal: true

require 'test_helper'

class FoundAccountTest < Minitest::Test
  include TestHelpers

  def found(issuer, kind, digits = nil)
    Dineritos::FoundAccount.of('issuer' => issuer, 'kind' => kind, 'last_digits' => digits)
  end

  def test_the_account_follows_from_the_bank_and_the_type
    with_ledger_dir do
      bank = found('BBVA', 'debit', '**** 4321')
      key, entry, opened_on = Dineritos::NewAccount.parse!(bank.values(bank.name, '2611'))

      assert_equal 'BBVA débito', key
      assert_equal({ 'beancount_account' => 'Assets:BBVA-débito', 'openai_prompt_type' => 'bbva',
                     'description' => 'Cuenta de débito, BBVA, termina en 4321' }, entry)
      assert_equal Date.new(2026, 11, 1), opened_on

      card = found('Plata', 'credit_card')
      _, entry, = Dineritos::NewAccount.parse!(card.values(card.name, '2611'))

      assert_equal({ 'beancount_account' => 'Liabilities:Plata-tarjeta', 'openai_prompt_type' => 'default',
                     'description' => 'Tarjeta de crédito, Plata' }, entry)
    end
  end

  def test_a_second_card_of_the_bank_has_its_digits_in_the_name
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'config', 'accounts.yaml'), "Plata tarjeta:\n  beancount_account: Liabilities:Plata\n")

      assert_equal 'Plata tarjeta-1234', found('Plata', 'credit_card', '1234').name
    end
  end

  def test_two_pdfs_are_of_one_account_only_when_the_digits_say_so
    card = found('BBVA', 'credit_card', '1234')

    assert card.same?(found('bbva', 'credit_card', 'x1234'))
    assert card.same?(found('BBVA México', 'credit_card', '1234'))
    refute card.same?(found('Plata', 'credit_card', '1234'))
    refute card.same?(found('BBVA', 'credit_card', '9999'))
    refute card.same?(found('BBVA', 'debit', '1234'))
    refute found('BBVA', 'credit_card').same?(found('BBVA', 'credit_card'))
  end

  # The bank comes from a model or a form, and goes into a path, a YAML and an `open` line.
  def test_a_strange_answer_makes_no_strange_account
    assert_equal 'Banco .. X open', found("Banco ../\n\"X\"{}open\xff", 'debit').issuer
    [[nil, 'debit'], ['BBVA', 'investment'], ['BBVA', nil], ['///', 'debit']].each do |issuer, kind|
      refute_predicate found(issuer, kind), :known?
    end
    refute_predicate Dineritos::FoundAccount.of(nil), :known?
  end
end
