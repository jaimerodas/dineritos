# frozen_string_literal: true

module Dineritos
  # Where the line of the first page goes, in a box of 100 by 100 from the top left. `months` are
  # [date, amount]. The scale is the round amounts around the lowest and the highest, not from zero,
  # because the line compares each month with the others.
  class Trend
    Point = Data.define(:date, :amount, :x, :y)

    def initialize(months)
      @months = months
      @low, @high = months.map { |_, amount| amount.to_f }.minmax
    end

    # Each month in the middle of its strip.
    def points
      @months.each_with_index.map do |(date, amount), i|
        Point.new(date:, amount:, x: ((i + 0.5) * 100 / @months.size).round(2), y: y(amount.to_f))
      end
    end

    # [label, y] of each line of the scale, the lowest first.
    def marks = scale.map { |value| [short(value), y(value)] }

    # Every third month has its name, and the last one, with a free month before it.
    def named?(index) = index == @months.size - 1 || ((index % 3).zero? && index < @months.size - 2)

    private

    def y(value) = (100 - ((value - scale.first) * 100 / (scale.last - scale.first))).round(2)

    def scale
      @scale ||= begin
        first = (@low / step).floor
        (first..[(@high / step).ceil, first + 1].max).map { |i| i * step }
      end
    end

    # The first of 1, 2, 5 or 10 times a power of ten that needs four steps or fewer.
    def step
      @step ||= begin
        spread = [@high - @low, @high.abs, 1.0].find(&:positive?) / 4
        power = 10.0**Math.log10(spread).floor
        [1, 2, 5, 10].map { |times| times * power }.find { |size| size >= spread }
      end
    end

    # 8.5M, 750K or 200, as charts.js writes an amount on a scale.
    def short(value)
      size, unit = [[1_000_000, 'M'], [1000, 'K']].find { |limit, _| value.abs >= limit } || [1, '']
      "#{format('%.6f', value / size).sub(/\.?0+\z/, '')}#{unit}"
    end
  end
end
