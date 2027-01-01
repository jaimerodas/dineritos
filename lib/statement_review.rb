# frozen_string_literal: true

require 'yaml'
require_relative 'review_row'

module Dineritos
  # Revisar's save, on the parsed blocks of one statement: the account, payee and narration that the
  # person chose for each unclassified row, the rules to remember, and then the account's rules, old
  # and new, on the rows left. It writes nothing: the route checks the ledger and commits.
  class StatementReview
    FIXME = BeancountDetailer::FIXME
    FIELDS = %w[account payee narration rule pattern foreign].freeze
    RULE_FIELDS = %w[payee narration account].freeze
    # Where the pattern of a new rule ends: at the RFC, the /REF of the charge, or the amount in
    # dollars, because the next charge of the same merchant has another reference and amount.
    PATTERN_END = %r{\s*(?:RFC ?[A-ZÑ&]{3,4}\d{6}|/REF|\(?D[óo]lar U\.S\.A\.|;\s).*\z}

    # The rows that cannot be saved, { line => message }. Then nothing is. `open` has the account
    # of each row that a second save can open, { line => account }, and `opening` the accounts that
    # the person already asked to open, { line => [account] }: the next save must send them again.
    class Invalid < StandardError
      attr_reader :rows, :open, :opening

      def initialize(rows, open = {}, opening = {})
        @rows = rows
        @open = open
        @opening = opening
        super('Revisa las filas marcadas: no se guardó nada.')
      end
    end

    # The pattern that the form offers for a new rule.
    def self.pattern(description)
      text = collapse(description)
      pattern = text.sub(PATTERN_END, '')
      pattern.empty? ? text : pattern
    end

    def self.collapse(text) = text.to_s.gsub(/\s+/, ' ').strip

    # { line => transaction } of the rows with one FIXME posting, `!` ones included: here a person chooses.
    def self.unclassified(blocks)
      blocks.filter_map { |block| Beancount::Transaction.new(block) if block[:type] == :transaction }
            .select { |tx| tx.parsed? && tx.postings_to(FIXME).size == 1 }
            .to_h { |tx| [tx.block[:line], tx] }
    end

    # The rules text, with the new rules once `apply` ran; the new rules, { pattern => fields }; and
    # the accounts that the save must open, each with the date of its first row: [[account, date]].
    attr_reader :rules, :added, :opened

    # `accounts` are the open ones, and `closed` is { account => date }. `open` has the accounts that
    # the person asked to open: each counts as open here when LedgerAccounts.openable? takes it.
    def initialize(path, rules:, accounts:, closed: {}, open: [])
      @blocks = Beancount::Parser.parse(path)
      @open = self.class.unclassified(@blocks)
      @rules = rules
      @known = YAML.safe_load(rules)&.dig('start_with')
      @known = {} unless @known.is_a?(Hash)
      @closed = closed
      @currencies = LedgerAccounts.currencies
      @opening = open.select { |account| LedgerAccounts.openable?(account, accounts, closed) }
      @accounts = accounts + @opening
      @added = {}
    end

    # `values` is the form: { line => { 'account', 'payee', 'narration', 'rule', 'pattern', 'parts' } },
    # where 'parts' is [{ 'account', 'amount' }], what "Dividir" takes out of the row, and 'foreign' the
    # amount in the currency of an account that does not take the row's. A row can also have 'cfdi',
    # the UUID of the tax document to link (CfdiLinks). The caller puts there the one that the server
    # matched, never a value of the form.
    def apply(values)
      chosen = choose(values)
      @chosen = chosen.each(&:write)
      @added.each { |pattern, fields| @rules = RulesText.with_rule(@rules, pattern, fields).first }
      detail_the_rest(chosen.map(&:transaction))
      self
    end

    def text = @blocks.flat_map { |block| block[:lines] }.join
    def remaining = self.class.unclassified(@blocks).size
    def classified = @open.size - remaining

    def counts
      { classified: classified, rules: @added.size, divided: @chosen.count { |row| row.parts.any? },
        linked: @chosen.count(&:uuid), remaining: remaining,
        opened: (opened.map(&:first) if opened.any?) }
    end

    def changed?(original) = text != original || !@added.empty?

    private

    def row(line, fields)
      transaction = @open[line.to_i]
      return unless transaction && fields.is_a?(Hash)

      choice = FIELDS.to_h { |name| [name, self.class.collapse(fields[name])] }
      ReviewRow.new(line.to_s, transaction, choice, TransactionFields.parts(fields['parts']),
                    fields['cfdi'], @currencies[choice['account']])
    end

    # The rows that change, and the rules to add in @added; Invalid when a row cannot be saved.
    def choose(values)
      rows = values.filter_map { |line, fields| row(line, fields) }
      check(rows)
      note_opened(rows)
      rows.each { |row| remember(row) }
      rows.select(&:changed?)
    end

    def check(rows)
      errors = by_line(rows) { |row| problem(row) }
      return if errors.empty?

      raise Invalid.new(errors, by_line(rows) { |row| row.accounts.find { |account| openable?(account) } },
                        by_line(rows) { |row| row.accounts & @opening })
    end

    def by_line(rows) = rows.to_h { |row| [row.line, yield(row)] }.compact

    def openable?(account) = LedgerAccounts.openable?(account, @accounts, @closed)

    # Each account to open that a row uses, from the date of the first such row.
    def note_opened(rows)
      @opened = @opening.filter_map do |account|
        first = rows.select { |row| row.accounts.include?(account) }.map { |row| row.transaction.block[:date] }.min
        [account, Date.iso8601(first)] if first
      end
    end

    # The first row with a pattern gives its rule; another row with the same pattern only gets classified.
    def remember(row)
      return if row.pattern.empty?

      @added[row.pattern] ||= row.choice.slice(*RULE_FIELDS).reject { |_, value| value.empty? }
    end

    def problem(row)
      account_problem(row) || row.amount_problem || (pattern_problem(row) unless row.pattern.empty?)
    end

    def account_problem(row) = row.accounts.reject(&:empty?).filter_map { |account| wrong(account) }.first

    def wrong(account)
      return CategoryNames.new(@accounts).unclear(account) unless account.include?(':')
      return LedgerAccounts.closed_on(account, @closed[account]) if @closed.key?(account)

      LedgerAccounts.missing(account) unless @accounts.include?(account)
    end

    def pattern_problem(row)
      unless self.class.collapse(row.transaction.description).start_with?(row.pattern)
        return 'El movimiento no empieza con el texto de «Cuando empiece con»'
      end
      return "Ya hay una regla «#{row.pattern}»" if @known.key?(row.pattern)

      '«Siempre» necesita una cuenta, un comercio o una nota' if row.choice.values_at(*RULE_FIELDS).all?(&:empty?)
    end

    # The account's rules, with the new ones, on the rows left. Never on a row that the person
    # filled in: the AMAZON rule, which sets no account, would blank the narration they typed.
    def detail_the_rest(chosen)
      touched = chosen.map { |transaction| transaction.block[:line] }
      rest = @blocks.reject { |block| touched.include?(block[:line]) }
      BeancountDetailer.apply(rest, Detailer::Rules.new(YAML.safe_load(@rules)))
    end
  end
end
