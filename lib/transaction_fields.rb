# frozen_string_literal: true

module Dineritos
  # Campos, the edit dialog's form, on the text of one transaction: what the form shows, and the
  # text that its save writes. The dialog's other tab, the text itself, is LedgerEdit's alone.
  module TransactionFields
    # An `event` or a `query` also has a header of two strings.
    FLAG = /\A(?:[*!]|txn)\z/

    module_function

    # { flag:, payee:, narration:, description:, source_desc:, postings: [{ index:, account:, rest: }] },
    # where `index` is the posting's line in the text and `rest` what follows its account. A posting
    # that Transaction#divisible can split also has `amount` and `currency`. Nil for any other
    # directive, and for a header that Beancount::Header cannot rewrite: the dialog then has only the text.
    def of(text)
      transaction = parse(text)
      return unless transaction.parsed? && transaction.flag.match?(FLAG)

      { flag: transaction.flag, payee: transaction.payee.to_s, narration: transaction.narration.to_s,
        description: transaction.description.to_s, source_desc: transaction.metadata.key?('source_desc'),
        postings: transaction.postings.map { |posting| posting_fields(text, transaction, posting) } }
    end

    # `text` with what Campos sent: the accounts, { index => account }, the splits,
    # { index => [{ 'account', 'amount' }] }, then the payee and the narration.
    # A field as it was, or an empty account, changes nothing; an empty payee removes it.
    # Transaction#apply keeps the first narration in `source_desc`, as the rules do.
    # A split that cannot be written raises Beancount::Transaction::SplitError.
    def apply(text, payee:, narration:, accounts:, splits: {})
      transaction = parse(text.to_s.gsub("\r\n", "\n"))
      if transaction.parsed?
        apply_accounts(transaction, accounts)
        apply_splits(transaction, splits)
        apply_header(transaction, payee: payee, narration: narration)
      end
      transaction.block[:lines].join
    end

    # The parts that a form sent for one posting, [[account, amount]], without the empty lines.
    def parts(sent)
      return [] unless sent.is_a?(Array)

      sent.grep(Hash).map { |part| part.values_at('account', 'amount').map { |value| value.to_s.strip } }
          .reject { |part| part.all?(&:empty?) }
    end

    def parse(text) = Beancount::Transaction.new(lines: text.lines)

    def posting_fields(text, transaction, posting)
      amount, currency = transaction.divisible(posting[:index])
      { index: posting[:index], account: posting[:account],
        rest: text.lines[posting[:index]].strip.delete_prefix(posting[:account]).strip,
        amount: amount&.to_s('F'), currency: currency }.compact
    end

    def apply_accounts(transaction, accounts)
      current = transaction.postings.to_h { |posting| [posting[:index], posting[:account]] }
      accounts.each do |index, account|
        account = account.to_s.strip
        next if account.empty? || [nil, account].include?(current[index.to_i])

        transaction.apply(account: account, posting_index: index.to_i)
      end
    end

    # From the last line up, and the last part first: each split adds a line under its posting.
    def apply_splits(transaction, splits)
      splits.sort_by { |index, _| -index.to_i }.each do |index, sent|
        parts(sent).reverse_each { |account, amount| transaction.split(index.to_i, account, amount) }
      end
    end

    # Only what changed: Transaction#apply records `source_desc` for any narration that it gets.
    def apply_header(transaction, **fields)
      changed = fields.reject { |name, value| value.nil? || value == transaction.public_send(name).to_s }
      transaction.apply(**changed.transform_values(&:strip)) unless changed.empty?
    end

    private_class_method :parse, :posting_fields, :apply_accounts, :apply_splits, :apply_header
  end
end
