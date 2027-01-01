# frozen_string_literal: true

require 'test_helper'

class NewAccountTest < Minitest::Test
  # An `open` that a save adds for its first posting: the first day of that month, and the month
  # before when the posting is on the 1st. A category opens before any statement.
  def test_the_open_date_is_the_first_of_the_month_before_the_posting
    %w[Expenses:Telefono Income:Sueldo].each do |category|
      assert_equal Date.new(2000, 1, 1), Dineritos::NewAccount.open_date(category, Date.new(2026, 11, 14))
    end
    assert_equal Date.new(2026, 11, 1), Dineritos::NewAccount.open_date('Assets:Otra', Date.new(2026, 11, 14))
    assert_equal Date.new(2026, 10, 1), Dineritos::NewAccount.open_date('Assets:Otra', Date.new(2026, 11, 1))
    assert_equal Date.new(2025, 12, 1), Dineritos::NewAccount.open_date('Assets:Otra', Date.new(2026, 1, 1))
  end
end
