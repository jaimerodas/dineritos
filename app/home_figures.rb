# frozen_string_literal: true

require 'bigdecimal'
require 'date'

module Dineritos
  # The net worth of today and how a year went, for the sentences of the first page. The same sums
  # as Patrimonio and Estado de resultados. `transfers` is what lacks its other side.
  class HomeFigures
    # A card closes once a month, and its statement takes some days more to come.
    CARD_DAYS = 60

    # `cards` is what the person paid in the last weeks to a card with no statement for it.
    # `trend` is [date, net worth] at the end of each of the last 12 months, and today.
    attr_reader :year, :transfers, :cards, :trend

    def initialize(reports, today)
      @today = today
      first = [reports.first_date || today, today].min
      # In January, the year that closed, because the new one has no statements yet. A ledger that
      # starts in January tells the new one.
      @year = Period.of((today << 1).clamp(first, today), :year)
      read_worth(reports, first)
      @flows = reports.income(year.from, year.to, roots: 'Income|Expenses|Equity')
      read_payments(reports)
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
    def left = earned - spent + unclassified - paid_cards

    # Payments of the year to a card with no statement for them: the spending itself is not here.
    def paid_cards = pesos(@flows.values_at(CardPayments::AWAY).compact)

    # What waits for Revisar, more than zero when more came in than went out. It is no spending yet:
    # a salary would take away from it.
    def unclassified = -pesos(@flows.values_at(BeancountDetailer::FIXME).compact)

    # What came in, or went out, through Equity: a donation, or the opening balance of an account.
    def entered = -pesos(root('Equity')) + paid_cards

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

    def read_payments(reports)
      @transfers = reports.opening(CardPayments::TRANSFERS, @today + 1, @today, mxn: false).reject { |_, n| n.zero? }
      @cards = away(reports, @today + 1) - away(reports, @today - CARD_DAYS)
    end

    def away(reports, date) = reports.opening(CardPayments::AWAY, date, date)['MXN'] || BigDecimal('0')
    def root(name) = @flows.select { |account, _| account.start_with?(name) }.values
    def pesos(amounts) = Reports.total(amounts)['MXN'] || BigDecimal('0')
  end
end
