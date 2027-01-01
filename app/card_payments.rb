# frozen_string_literal: true

module Dineritos
  # The card payments (CardPayments) outside Revisar's form: the `open` of the account that a save can
  # need, and what the first page says. Reopens App.
  class App
    helpers do
      # Revisar's form with what only the server knows: the tax document of each row, and the account of
      # each card payment.
      def review_form(path)
        rows = review_rows(StatementRows.read(path, Config.accounts[params[:account]]))
        CardPayments.new(params[:account]).fill(linked_values(rows), rows)
      end

      # [[account, date]] for `opening`: what the person asked to open, and the account of the card
      # payments, which has no name that they know.
      def review_opening(review)
        away = CardPayments::AWAY
        new = review.text.include?(away) && !LedgerAccounts.active.include?(away)
        new ? [*review.opened, [away, CardPayments::FIRST_USE]] : review.opened
      end

      def cards_lines(amount)
        return [] unless amount.positive?

        [['pending', "Falta el estado de cuenta de una tarjeta: le pagaste #{datum(amount)}", nil, '/upload']]
      end
    end
  end
end
