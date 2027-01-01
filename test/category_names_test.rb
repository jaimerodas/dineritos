# frozen_string_literal: true

require 'test_helper'

class CategoryNamesTest < Minitest::Test
  NAMES = Dineritos::CategoryNames.new(
    ['Pago de Zeus', 'Pago de una tarjeta sin subir', 'Assets:Plata', 'Equity:Donaciones',
     'Expenses:Fees:Plata', 'Expenses:Food:Coffee', 'Expenses:Food:Rest',
     'Expenses:Luz-agua-y-gas', 'Expenses:Otros-gastos', 'Expenses:Súper',
     'Expenses:Súper-regalos', 'Income:Otros-ingresos']
  )

  def test_takes_what_a_person_writes
    { 'super' => 'Expenses:Súper', ' LUZ ' => 'Expenses:Luz-agua-y-gas', 'Luz, agua' => 'Expenses:Luz-agua-y-gas',
      'coffee' => 'Expenses:Food:Coffee', 'food coffee' => 'Expenses:Food:Coffee',
      'fees plata' => 'Expenses:Fees:Plata',
      'pago de zeus' => 'Pago de Zeus', 'pago tarjeta' => 'Pago de una tarjeta sin subir',
      'Expenses:food' => 'Expenses:food',
      '' => '', nil => '', '!!' => 'Expenses:' }.each { |text, account| assert_resolves account, text }
  end

  def test_a_word_that_nothing_has_is_a_new_category
    assert_resolves 'Expenses:Lu', 'lu'
    assert_resolves 'Expenses:Mascota', 'mascota'
    assert_equal 'Income:Aguinaldo', NAMES.resolve('aguinaldo', BigDecimal('10'))
  end

  def test_what_is_not_clear_stays_and_says_its_names
    %w[otros food plata donaciones pago].each { |text| assert_resolves text, text }
    assert_equal '«otros» puede ser Expenses:Otros-gastos o Income:Otros-ingresos. Escribe el nombre completo.',
                 NAMES.unclear('otros')
    assert_includes NAMES.unclear('donaciones'), 'Equity:Donaciones. '
  end

  private

  def assert_resolves(account, text) = assert_equal(account, NAMES.resolve(text, BigDecimal('-10')), text.inspect)
end
