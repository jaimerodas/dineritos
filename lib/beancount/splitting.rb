# frozen_string_literal: true

require 'bigdecimal'

module Dineritos
  module Beancount
    # Transaction's "Dividir": one posting becomes two, and the transaction balances as before. And
    # `exchange`: one posting changes currency, for the same total.
    module Splitting
      # A posting that is an account and an amount, and one that is an account alone.
      PLAIN_RE = /\A\s+\S+\s+(-?[\d,]+(?:\.\d+)?)\s+([A-Z][A-Z0-9._'-]*)\s*\z/
      ELIDED_RE = /\A\s+\S+\s*\z/
      ACCOUNT_RE = /\A[[:upper:]][[:word:]:-]*\z/

      # What a person types: 1052.62 or 1,052.62. Never 366,15, which would be read as 36,615.
      TYPED_RE = /\A(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?\z/

      # A split or an exchange that cannot be written. The message is for the person.
      class SplitError < StandardError; end

      # [amount, currency] of the posting on line `index`, as a split can divide it: the amount that it
      # has, or the one that it leaves out. Nil for a posting with a cost, a price or a comment, whose
      # split is a hand edit.
      def divisible(index)
        line = @block[:lines][index] if postings.any? { |posting| posting[:index] == index }
        return unless line

        line.match?(ELIDED_RE) ? left_out(index) : plain(index)
      end

      # Takes `amount`, a positive number or its text, out of the posting on line `index`, into a new
      # posting on `account` under it. The part has the sign and the currency of the posting, which
      # keeps the rest. SplitError when it cannot.
      def split(index, account, amount)
        whole, currency = divisible(index)
        raise SplitError, 'Esta partida no se puede dividir' unless whole
        raise SplitError, 'Falta la cuenta de la parte' unless account.to_s.match?(ACCOUNT_RE)

        part = part_of(whole, amount, currency)
        @block[:lines][index, 1] = divided(@block[:lines][index], whole - part, account, part, currency)
        reset_cache
      end

      # Puts the posting on line `index` on `account`, which takes only `currency`: `amount` of it, for
      # all that the posting has (`366.15 USD @@ 7,026.22 MXN`). It changes nothing when the posting is
      # in that currency, or has a cost or a price: the check of the ledger judges those.
      def exchange(index, account, amount, currency)
        whole, from = divisible(index)
        return if whole.nil? || from == currency

        units = units_of(account, amount, currency) * (whole <=> 0)
        price = "#{exact(units)} #{currency} @@ #{exact(whole.abs)} #{from}"
        @block[:lines][index] = "#{@block[:lines][index][/\A\s*/]}#{account}  #{price}#{@header.eol}"
        reset_cache
      end

      private

      def units_of(account, amount, currency)
        amount = amount.to_s.strip
        missing = "La cuenta #{account} solo acepta #{currency}: falta el monto en #{currency}"
        raise SplitError, missing if amount.empty?

        units = BigDecimal(amount.delete(',')) if amount.match?(TYPED_RE)
        return units if units&.positive?

        raise SplitError, "El monto en #{currency} debe ser un número mayor que cero, como 1,052.62"
      end

      # With each decimal that the value has: a total cut to cents would not balance.
      def exact(value) = money(value, [2, value.scale].max)

      # `line`, a posting, with `rest` as its amount, and under it a posting of `part` on `account`.
      def divided(line, rest, account, part, currency)
        places = [2, rest.scale, part.scale].max
        [[line[/\S+/], rest], [account, part]].map do |to, value|
          "#{line[/\A\s*/]}#{to}  #{money(value, places)} #{currency}#{@header.eol}"
        end
      end

      def plain(index)
        match = PLAIN_RE.match(@block[:lines][index].chomp)
        [BigDecimal(match[1].delete(',')), match[2]] if match
      end

      # What the posting without an amount takes: the opposite of the others, when each of them is
      # an account and an amount and all are in one currency.
      def left_out(index)
        others = (postings.map { |posting| posting[:index] } - [index]).map { |other| plain(other) }
        [-others.sum(&:first), others.first.last] if others.all? && others.map(&:last).uniq.one?
      end

      # `amount` with the sign of `whole`, when it is more than zero and less than `whole`.
      def part_of(whole, amount, currency)
        part = BigDecimal(amount.to_s.delete(', '), exception: false)
        return whole.negative? ? -part : part if part&.positive? && part < whole.abs

        raise SplitError, "El monto de la parte debe ser mayor que cero y menor que #{money(whole.abs)} #{currency}"
      end

      # "1,234.50", as the converters write an amount.
      def money(value, places = 2) = Converters::Amounts.group(format("%.#{places}f", value))
    end
  end
end
