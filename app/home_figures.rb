# frozen_string_literal: true

require 'bigdecimal'
require 'date'

module Dineritos
  # The net worth of today and how a year went, for the sentences of the first page. The same sums
  # as Patrimonio and Estado de resultados. `transfers` is what lacks its other side.
  class HomeFigures
    # `trend` is [date, net worth] at the end of each of the last 12 months, and today.
    attr_reader :year, :transfers, :trend

    def initialize(reports, today)
      @today = today
      first = [reports.first_date || today, today].min
      # In January, the year that closed, because the new one has no statements yet. A ledger that
      # starts in January tells the new one.
      @year = Period.of((today << 1).clamp(first, today), :year)
      read_worth(reports, first)
      @flows = reports.income(year.from, year.to, roots: 'Income|Expenses|Equity')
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
    def spent = pesos(root('Expenses')) + unclassified
    def left = earned - spent + unclassified

    # What waits for Revisar, more than zero when more came in than went out. It is no spending yet:
    # a salary would take away from it.
    def unclassified = -pesos(@flows.values_at(BeancountDetailer::FIXME).compact)

    # What came in, or went out, through Equity: a donation, or the opening balance of an account.
    def entered = -pesos(root('Equity'))

    # What nothing else explains: prices and the dollar.
    def rest = grown - left - entered

    def unpriced = [@worth, @before, @after, @flows].compact.flat_map(&:values).flat_map(&:keys).uniq - ['MXN']

    private

    # The comparison needs a date that Patrimonio shows.
    def read_worth(reports, first)
      dates = NetWorth.dates(first, @today)
      @worth = reports.worth(@today)
      @before = reports.worth(eve) if dates.include?(eve)
      @after = closed? ? reports.worth(year.to) : @worth
      months = dates.last(13)
      # Two points are a line that says nothing new.
      @trend = months.size > 2 ? months.zip(reports.worth_over(months)) : []
    end

    def root(name) = @flows.select { |account, _| account.start_with?(name) }.values
    def pesos(amounts) = Reports.total(amounts)['MXN'] || BigDecimal('0')
  end
end
