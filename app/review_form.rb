# frozen_string_literal: true

module Dineritos
  # What a save of Revisar reads from its form: the full name of each category, the tax document of each
  # row and the account of each card payment. Reopens App.
  class App
    helpers do
      # StatementReview takes it. A refused save shows the full name of each category that the person wrote.
      def review_form(path)
        rows = review_rows(StatementRows.read(path, Config.accounts[params[:account]]))
        @review_values = named_values(rows)
        CardPayments.new(params[:account]).fill(linked_values(rows), rows)
      end

      # The form, where 'cfdi' is a ticked box, with the UUID that the server matches to that
      # row in its place: a value of the form never becomes a link.
      def linked_values(rows)
        invoices = CfdiMatch.of(rows)
        review_values.to_h do |line, fields|
          next [line, fields] unless fields.is_a?(Hash)

          [line, fields.merge('cfdi' => (invoices[line.to_i]&.uuid if fields['cfdi']))]
        end
      end
    end

    helpers do
      # What Cuenta lists.
      def review_accounts(key)
        CardPayments.choices(key) + (LedgerAccounts.active - [StatementReview::FIXME, CardPayments::AWAY])
      end

      # The form with the full name of each category (CategoryNames), in the parts of a divided row too.
      def named_values(rows)
        names = CategoryNames.new(review_accounts(params[:account]))
        amounts = rows.to_h { |row| [row[:line].to_s, row[:amount]] }
        review_values.to_h do |line, fields|
          [line, fields.is_a?(Hash) ? named_fields(fields) { |text| names.resolve(text, amounts[line]) } : fields]
        end
      end

      def named_fields(fields, &name)
        parts = fields['parts'].is_a?(Array) ? fields['parts'].grep(Hash) : []
        fields.merge('account' => name.call(fields['account']),
                     'parts' => parts.map { |part| part.merge('account' => name.call(part['account'])) })
      end
    end
  end
end
