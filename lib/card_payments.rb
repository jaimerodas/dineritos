# frozen_string_literal: true

require 'date'

module Dineritos
  # A payment to a credit card, in Revisar: money that moves, and no spending. The person picks a
  # sentence, and the account follows. Both halves of a payment go to one account, where they add up
  # to zero. That is Assets:Transfers while the statement of the card can still come, and AWAY when
  # none covers it: a card that is not in the ledger, or a month before its first statement.
  # shortcut: two equal payments in one save can both take the one half that waits; pair them off if
  # that happens.
  class CardPayments
    # Both sides of a transfer between two statements post here, so the account is zero once both
    # statements are in the ledger (docs/rules.md).
    TRANSFERS = 'Assets:Transfers'
    # Out of the net worth: the card's debt is not in the ledger either.
    AWAY = 'Equity:Tarjetas-sin-subir'
    # Its `open` goes on the first of this month (NewAccount.open_date), before any older statement.
    FIRST_USE = Date.new(2000, 1, 2)
    NO_RULE = '«Siempre» no sirve en este pago, porque la tarjeta no estaba aquí cuando lo hiciste'
    OTHER = 'Pago de una tarjeta sin subir'
    THIS = 'Pago de esta tarjeta'
    # A bank and a card can date one payment some days apart.
    NEAR = 7

    class << self
      # What Revisar offers in a statement of `key`.
      def choices(key) = card?(key) ? [THIS] : [*cards.map { |card| "Pago de #{card}" }, OTHER]

      def cards = AccountConfig.active.keys.select { |key| card?(key) }

      def card?(key)
        config = Config.accounts[key]
        config['beancount_account'].to_s.start_with?('Liabilities:') && Pipeline.for(config).runs_detailer?
      end
    end

    def initialize(key)
      @card = self.class.card?(key)
      @choices = self.class.choices(key)
    end

    # Revisar's form, { line => fields }, with the account in the place of each sentence. AWAY never goes
    # into a rule, because the statement of the card can be here for the next payment.
    def fill(values, rows)
      rows = rows.to_h { |row| [row[:line].to_s, row] }
      values.to_h do |line, fields|
        [line, rows[line] && fields.is_a?(Hash) ? filled(line, fields, rows[line]) : fields]
      end
    end

    # The account of a row (StatementRows) for what the person wrote, or nil when that is no payment.
    def account(written, row)
      return unless @choices.include?(written) && row[:amount]

      [AWAY, TRANSFERS].find { |account| waits?(account, row) } ||
        (written == THIS || covered?(written, row) ? TRANSFERS : AWAY)
    end

    private

    def filled(line, fields, row)
      account = account(fields['account'], row)
      return fields unless account
      raise StatementReview::Invalid, { line => NO_RULE } if account == AWAY && fields['rule']

      fields.merge('account' => account)
    end

    # The other half of the row is in `account`, and nothing took it yet. A bank has one half and a card
    # the other, so a transfer between two banks is no half.
    def waits?(account, row)
      near = rows.select { |other| other[:accounts] == [account] && near?(other, row) }
      amounts(near, !@card).count(-row[:amount]) > amounts(near, @card).count(row[:amount])
    end

    def amounts(rows, card) = rows.select { |row| row[:card] == card }.map { |row| row[:amount] }

    def near?(one, other)
      first, second = [one, other].map { |row| Date.iso8601(row[:date]) }
      one[:currency] == other[:currency] && (first - second).abs <= NEAR
    end

    def rows
      @rows ||= Config.accounts.flat_map do |key, config|
        Config.statement_periods(key).flat_map do |period|
          StatementRows.read(Config.statement_path(key, period, 'beancount'), config)
                       .map { |row| row.merge(card: self.class.card?(key)) }
        end
      end
    end

    # The first statement of the card is from before the payment, so the payment is in one of them or
    # in one that is still to come.
    def covered?(written, row)
      key = written.delete_prefix('Pago de ')
      first = Config.statement_periods(key).first if Config.accounts.key?(key)
      return false unless first

      before = (Date.strptime(first, '%y%m') << 1).strftime('%y%m')
      Date.iso8601(row[:date]) > AccountConfig.closing(before, Config.accounts[key]['cutoff_day'])
    end
  end
end
