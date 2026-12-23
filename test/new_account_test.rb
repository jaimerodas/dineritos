# frozen_string_literal: true

require 'test_helper'

class NewAccountTest < Minitest::Test
  # An `open` that a save adds for its first posting: the first day of that month, and the month
  # before when the posting is on the 1st.
  def test_the_open_date_is_the_first_of_the_month_before_the_posting
    assert_equal Date.new(2026, 11, 1), Dineritos::NewAccount.open_date(Date.new(2026, 11, 14))
    assert_equal Date.new(2026, 10, 1), Dineritos::NewAccount.open_date(Date.new(2026, 11, 1))
    assert_equal Date.new(2025, 12, 1), Dineritos::NewAccount.open_date(Date.new(2026, 1, 1))
  end
end
