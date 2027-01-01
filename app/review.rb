# frozen_string_literal: true

module Dineritos
  # Revisar: the unclassified rows of one statement as one form. A save applies every row, adds the
  # rules that the person asked for, runs the account's rules on the rows left (StatementReview),
  # checks the ledger once, and commits and pushes once. Reopens App to keep app.rb a table of contents.
  class App
    # What a save did, for its notice: the query parameter of each count, and its noun.
    REVIEW_DONE = { classified: %w[clasificada clasificadas], new_rules: ['regla nueva', 'reglas nuevas'],
                    divided: %w[dividida divididas], linked: ['con su factura', 'con su factura'] }.freeze
    STALE_REVIEW = 'El estado de cuenta cambió mientras lo revisabas (una corrida o un pull). ' \
                   'Esto es lo que tiene ahora: elige otra vez.'

    post '/accounts/:account/:yymm/review', PERIOD do
      rules_account!
      account, period = params.values_at(:account, :yymm)
      path = statement_paths(account, period)[:beancount]
      halt 404, 'No existe ese estado de cuenta' unless File.exist?(path)

      done = Ledger.lock { save_review(path, "#{account} #{period}") }
      redirect review_redirect(account, period, done), 303
    rescue StatementReview::Invalid => e
      show_review(account, period, 422, error: e.message, errors: e.rows, open: e.open, opening: e.opening)
    rescue LedgerEdit::Stale
      show_review(account, period, 409, error: STALE_REVIEW, values: {})
    rescue LedgerEdit::Invalid, Psych::SyntaxError => e
      show_review(account, period, 422, error: e.message)
    rescue Reports::Error => e
      show_review(account, period, 502, error: "No se pudo validar el ledger: #{e.message}")
    end

    helpers do
      # The rows that Revisar offers: one Expenses:FIXME posting, which the chosen account replaces.
      def review_rows(rows) = rows.select { |row| row[:accounts].count(StatementReview::FIXME) == 1 }

      # The form as sent: { line => { 'account', 'payee', 'narration', 'rule', 'pattern' } }.
      def review_values = params['choice'].is_a?(Hash) ? params['choice'] : {}

      # A refused save: the page again, with the values that the person typed unless they are stale.
      def show_review(account, period, status, **review)
        self.status(status)
        statement_page(account, period, view: :review, review: { values: review_values }.merge(review))
      end

      # Revisar's form: what a refused save shows again, the autocomplete and the guesses.
      # The other views read none of it.
      # `rows` are the rows of the form. `invoices` is { line => CfdiMatch::Match }: the tax
      # document that each row most likely paid.
      def review_locals(account, period, view, review, rows)
        return {} unless view == :review

        invoices = CfdiMatch.of(rows)
        { review: { error: nil, errors: {}, open: {}, opening: {}, values: {} }.merge(review),
          accounts: CardPayments.choices(account) + (LedgerAccounts.active - [StatementReview::FIXME, CardPayments::AWAY]),
          payees: LedgerAccounts.payees, invoices: invoices,
          currencies: LedgerAccounts.currencies,
          **suggest_locals(account, period, rows.select { |row| invoices[row[:line]] }) }
      end

      # Under the ledger's lock: { classified:, rules:, remaining:, push: }. The digest is the file
      # that the page showed: a job or a pull since then may have moved the lines.
      def save_review(path, label)
        text = File.read(path)
        raise LedgerEdit::Stale unless params[:digest] == Digest::SHA256.hexdigest(text)

        review = reviewed(path)
        return review.counts unless review.changed?(text)

        write_review(path, text, review)
        review.counts.merge(push: push_review(label))
      end
    end

    helpers do
      # The form on the statement, with the accounts of "Abrir la cuenta y guardar".
      def reviewed(path)
        accounts = LedgerAccounts.active | [CardPayments::AWAY]
        StatementReview.new(path, rules: rules_content, accounts: accounts, closed: LedgerAccounts.closed,
                                  open: asked_to_open).apply(review_form(path))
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

      # The rules file is written after the check passes, so a refused save leaves every file as it was.
      def write_review(path, text, review)
        opening(review_opening(review)) do
          LedgerEdit.new(file: ledger_relative(path), line: nil, checker: self.class.reports)
                    .save(original: text, edited: review.text)
        end
        File.write(Config.rules_path(params[:account]), review.rules) unless review.added.empty?
      end

      # The files are saved and committed either way: a failed push only says so.
      def push_review(label)
        commit("Revisión #{label}")
        nil
      rescue LedgerRepo::Error => e
        e.message
      end
    end

    helpers do
      def review_redirect(account, period, done)
        "/accounts/#{Rack::Utils.escape_path(account)}/#{period}#{'/review' if done[:remaining].positive?}?" \
          "#{Rack::Utils.build_query(review_query(done))}"
      end

      def review_query(done)
        counts = done.slice(:divided, :linked).select { |_, count| count.to_i.positive? }
        { classified: done[:classified], new_rules: (done[:rules] if done[:rules].positive?), **counts,
          'opened[]' => done[:opened], push: done[:push] }.compact
      end

      def review_notice
        text = review_done.empty? ? 'Nada que guardar' : review_done.join(', ')
        params[:push] ? "#{text}. Guardado, pero no se pudo subir: #{params[:push]}" : text
      end

      def review_done
        opened = Array(params[:opened]).grep(String)
        REVIEW_DONE.filter_map { |name, (one, many)| count_of(params[name].to_i, one, many) } +
          [("#{opened.one? ? 'cuenta nueva' : 'cuentas nuevas'} #{opened.join(', ')}" if opened.any?)].compact
      end

      def count_of(count, one, many) = ("#{count} #{count == 1 ? one : many}" if count.positive?)
    end
  end
end
