# frozen_string_literal: true

module Dineritos
  # One row of Revisar's form: its line, its transaction, its fields, each on one line as a Beancount
  # string must be, and the parts that "Dividir" takes out of it, [[account, amount]]. The pattern
  # counts only with its Siempre box, and when a rule can hold the row (`simple?`). `link` is the UUID
  # of the tax document that the person accepted for the row (CfdiLinks), or nil. `currency` is the
  # only one that the account takes, or nil: choice['foreign'] is the amount in it, when the row is
  # in another.
  ReviewRow = Data.define(:line, :transaction, :choice, :parts, :link, :currency) do
    def pattern = choice['rule'].empty? || !simple? ? '' : choice['pattern']
    def accounts = [choice['account'], *parts.map(&:first)]
    def changed? = !(changes.empty? && parts.empty? && uuid.nil?)
    def uuid = link.to_s[CfdiDocument::UUID]

    # The account, and the payee and narration where they differ from what the row shows: the
    # narration shows only after a rule or a person replaced the description. An empty field keeps.
    def changes
      shown = { 'payee' => transaction.payee.to_s,
                'narration' => transaction.metadata.key?('source_desc') ? transaction.narration.to_s : '' }
      choice.slice('account', 'payee', 'narration').reject { |name, value| value.empty? || value == shown[name] }
            .transform_keys(&:to_sym)
    end

    # The amounts, then the fields: a new narration adds a line over the postings. The link goes
    # last, because its line moves the postings down.
    def write
      fields = dated(changes)
      index = amounts(transaction)
      transaction.apply(**fields, posting_index: index) unless fields.empty?
      transaction.annotate(CfdiLinks::KEY, uuid) if uuid
    end

    # What Transaction#split and #exchange say, tried on a copy of the transaction, or nil.
    def amount_problem
      amounts(Beancount::Transaction.new(transaction.block.merge(lines: transaction.block[:lines].dup)))
      nil
    rescue Beancount::Transaction::SplitError => e
      e.message
    end

    private

    # With Siempre, the row gets the narration that its rule gives: a date code becomes the row's date.
    def dated(fields)
      return fields if pattern.empty? || !fields[:narration]

      fields.merge(narration: Detailer::Rules.dated(fields[:narration], transaction.block[:date]))
    end

    # No parts, and no amount in another currency.
    def simple? = parts.empty? && [nil, transaction.divisible(fixme)&.last].include?(currency)

    # The line of the FIXME posting.
    def fixme = transaction.postings_to(BeancountDetailer::FIXME).first[:index]

    # The parts, and then the rest in the currency of the account. Gives the line of the posting.
    def amounts(transaction)
      index = fixme
      parts.reverse_each { |account, amount| transaction.split(index, account, amount) }
      transaction.exchange(index, choice['account'], choice['foreign'], currency) if currency
      index
    end
  end
end
