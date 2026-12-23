# frozen_string_literal: true

require 'bigdecimal'
require 'date'

module Frijolero
  # One level of Patrimonio: the assets and the debts month by month, in groups that open down
  # the account tree. A snapshot is one Reports.worth, {account => {currency => BigDecimal}}.
  class NetWorth
    # {slug => [name, the account its tree starts at]}. The order sets the color of each group.
    GROUPS = { 'bienes' => %w[Bienes Assets], 'inversiones' => %w[Inversiones Assets:Investments],
               'efectivo' => %w[Efectivo Assets], 'deudas' => %w[Deudas Liabilities],
               'otros' => %w[Otros Assets] }.freeze
    # Money on its way: owed to the person, or between two accounts.
    IN_TRANSIT = %w[Assets:Accounts-Receivable Assets:Transfers].freeze

    # `accounts` are the ones that the band adds up. `slot` is its color.
    Band = Data.define(:key, :name, :slot, :accounts, :values)

    # The last day of each closed month after the one of `first`, then today. In its first month a
    # ledger has only some of its accounts, so the rest would look like growth. Ten years at most:
    # each date is a query, and a transaction with the year 1026 must not ask for twelve thousand.
    def self.dates(first, today)
      second_month = Date.new(first.year, first.month, 1) >> 1
      [*([second_month, today << 120].max...today).select { |day| day.next_day.day == 1 }, today]
    end

    attr_reader :slug, :root

    # The groups, or with a `slug` what that group has under `root`.
    def initialize(snapshots, slug = nil, root = nil)
      @snapshots = snapshots
      @slug = slug
      @root = root || GROUPS.dig(slug, 1)
    end

    # In order of appearance, so an account that opens later takes the next color and moves no other.
    def accounts
      @accounts ||= begin
        all = @snapshots.flat_map { |snapshot| snapshot.keys.sort }.uniq
        slug ? all.select { |account| group(account) == slug && within?(account, root) } : all
      end
    end

    # What the person has today, then the debts, then what is at zero, the biggest first in each. A
    # band that was always zero is left out.
    def bands
      @bands ||= all_bands.reject { |band| band.values.all?(&:zero?) }
                          .sort_by { |band| [[1, -1, 0].index(band.values.last <=> 0), -band.values.last.abs] }
    end

    def total = bands.sum(BigDecimal('0')) { |band| band.values.last }

    # What had no price in MXN in some month, so no band has it there.
    def unpriced = @snapshots.flat_map { |s| s.slice(*accounts).values }.flat_map(&:keys).uniq - ['MXN']

    private

    def within?(account, root) = account == root || account.start_with?("#{root}:")

    # An account with a statement is cash, unless it is an investment. What is left has no
    # statement and is not on its way: property and cars.
    def group(account)
      return 'deudas' if within?(account, 'Liabilities')
      return 'inversiones' if within?(account, GROUPS['inversiones'].last)
      return 'otros' if IN_TRANSIT.any? { |parent| within?(account, parent) }

      with_statement.any? { |parent| within?(account, parent) } ? 'efectivo' : 'bienes'
    end

    def with_statement
      @with_statement ||= Config.accounts.values.flat_map do |config|
        [config['beancount_account'], *config['accounts']&.values]
      end.compact
    end

    # The account one step under `root` that holds `account`, or `root` for its own postings.
    def child(account)
      rest = account.delete_prefix(root).split(':')[1]
      rest ? "#{root}:#{rest}" : root
    end

    def all_bands
      groups = accounts.group_by { |account| slug ? child(account) : group(account) }
      groups.each_with_index.map { |(key, names), index| band(key, names, index) }
    end

    def band(key, names, index)
      name, slot = slug ? [key.delete_prefix("#{root}:"), index] : [GROUPS[key].first, GROUPS.keys.index(key)]
      values = @snapshots.map { |snapshot| names.sum(BigDecimal('0')) { |account| snapshot.dig(account, 'MXN') || 0 } }
      Band.new(key: key, name: name, slot: slot, accounts: names, values: values)
    end
  end
end
