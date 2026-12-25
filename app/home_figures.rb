# frozen_string_literal: true

require 'bigdecimal'
require 'date'

module Dineritos
  # The net worth of today and how a year went, for the sentences of the first page. The same sums
  # as Patrimonio and Estado de resultados. `transfers` is what lacks its other side.
  class HomeFigures
    attr_reader :year, :transfers

    def initialize(reports, today)
      @today = today
      first = [reports.first_date || today, today].min
      # In January, the year that closed, because the new one has no statements yet. A ledger that
      # starts in January tells the new one.
      @year = Period.of((today << 1).clamp(first, today), :year)
      read_worth(reports, first)
      @flows = reports.income(year.from, year.to)
      @transfers = reports.opening(Dashboard::TRANSFERS, today + 1, today, mxn: false).reject { |_, n| n.zero? }
    end

    # The last day before the year.
    def eve = year.from - 1
    def closed? = year.to < @today
    def compared? = !@before.nil?
    def empty? = @worth.empty? && @flows.empty?

    def net = pesos(@worth.values)
    def grown = pesos(@after.values) - pesos(@before.values)
    def earned = -pesos(root('Income'))
    def spent = pesos(root('Expenses'))
    def left = earned - spent

    # What earning and spending do not explain: prices, the dollar, the opening balance of an account.
    def rest = grown - left

    def unpriced = [@worth, @before, @after, @flows].compact.flat_map(&:values).flat_map(&:keys).uniq - ['MXN']

    private

    # The comparison needs a date that Patrimonio shows.
    def read_worth(reports, first)
      @worth = reports.worth(@today)
      @before = reports.worth(eve) if NetWorth.dates(first, @today).include?(eve)
      @after = closed? ? reports.worth(year.to) : @worth
    end

    def root(name) = @flows.select { |account, _| account.start_with?(name) }.values
    def pesos(amounts) = Reports.total(amounts)['MXN'] || BigDecimal('0')
  end
end
