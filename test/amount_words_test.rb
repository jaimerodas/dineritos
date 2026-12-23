# frozen_string_literal: true

require 'test_helper'

class AmountWordsTest < Minitest::Test
  def words(amount, currency = 'MXN') = Dineritos::AmountWords.of((amount * 1_000_000).round, currency)

  def test_it_writes_an_amount_of_pesos_in_words
    { 0 => 'Cero pesos 00/100 M.N.', 1 => 'Un peso 00/100 M.N.', 16 => 'Dieciséis pesos 00/100 M.N.',
      21 => 'Veintiún pesos 00/100 M.N.', 31 => 'Treinta y un pesos 00/100 M.N.', 40 => 'Cuarenta pesos 00/100 M.N.',
      100 => 'Cien pesos 00/100 M.N.', 101 => 'Ciento un pesos 00/100 M.N.',
      1044 => 'Mil cuarenta y cuatro pesos 00/100 M.N.', 21_000 => 'Veintiún mil pesos 00/100 M.N.',
      100_500 => 'Cien mil quinientos pesos 00/100 M.N.', 1_000_000 => 'Un millón de pesos 00/100 M.N.',
      2_500_000.5 => 'Dos millones quinientos mil pesos 50/100 M.N.',
      2_000_000_000 => 'Dos mil millones de pesos 00/100 M.N.',
      987_654_321.09 => 'Novecientos ochenta y siete millones seiscientos cincuenta y cuatro mil ' \
                        'trescientos veintiún pesos 09/100 M.N.' }.each do |amount, text|
      assert_equal text, words(amount)
    end
  end

  def test_it_rounds_to_cents
    assert_equal 'Mil pesos 00/100 M.N.', Dineritos::AmountWords.of(999_995_000, 'MXN')
    assert_equal 'Diez pesos 12/100 M.N.', Dineritos::AmountWords.of(10_123_456, 'MXN')
  end

  def test_another_currency_has_its_code
    assert_equal 'Mil 00/100 USD', words(1000, 'USD')
  end
end
