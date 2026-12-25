# frozen_string_literal: true

require 'test_helper'
require_relative '../../app/trend'

class TrendTest < Minitest::Test
  def trend(*amounts) = Dineritos::Trend.new(amounts.map { |amount| [nil, BigDecimal(amount.to_s)] })

  # The scale starts near the lowest, on a round amount, and a point on a line is on that line.
  def test_the_scale_is_the_round_amounts_around_the_line
    line = trend(5_050_000, 8_600_000, 10_000_000)

    assert_equal %w[4M 6M 8M 10M], line.marks.map(&:first)
    assert_equal 0.0, line.points.last.y
    assert_equal [16.67, 50.0, 83.33], line.points.map(&:x)
    assert_equal([%w[10M 100.0], %w[10.1M 50.0], %w[10.2M 0.0]],
                 trend(10_010_000, 10_190_000).marks.values_at(0, 2, 4).map { |mark| mark.map(&:to_s) })
  end

  def test_the_labels_are_short
    assert_equal %w[980K 1M 1.02M], trend(985_000, 1_015_000).marks.values_at(0, 2, 4).map(&:first)
    assert_equal %w[-1K -500 0 500], trend(-900, 400).marks.map(&:first)
  end

  # A net worth that never changed, or that is zero, still has a scale around it.
  def test_a_flat_line_is_inside_the_scale
    [7, -7, 0, 1000, 0.3].each do |amount|
      line = trend(amount, amount, amount)

      assert_equal 1, line.points.map(&:y).uniq.size
      assert_includes 0..100, line.points.first.y
      assert_operator line.marks.size, :>=, 2
    end
  end

  def test_the_names_do_not_touch_the_last_one
    named = ->(size) { (0...size).select { |i| trend(*1..size).named?(i) } }

    assert_equal [0, 3, 6, 9, 12], named.call(13)
    assert_equal [0, 3, 7], named.call(8)
    assert_equal [0, 2], named.call(3)
  end
end
