# frozen_string_literal: true

module Dineritos
  # One row of Revisar's form: its line, its transaction, its fields, each on one line as a Beancount
  # string must be, and the parts that "Dividir" takes out of it, [[account, amount]]. The pattern
  # counts only with its Regla box, and never with a part: a rule cannot hold a split. `link` is
  # the UUID of the tax document that the person accepted for the row (CfdiLinks), or nil.
  ReviewRow = Data.define(:line, :transaction, :choice, :parts, :link) do
    def pattern = choice['pattern']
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

    # The parts, then the fields: a new narration adds a line over the postings. The link goes
    # last, because its line moves the postings down.
    def write
      index = divide(transaction)
      transaction.apply(**dated(changes), posting_index: index) unless changes.empty?
      transaction.annotate(CfdiLinks::KEY, uuid) if uuid
    end

    # What Transaction#split says about the parts, tried on a copy of the transaction, or nil.
    def split_problem
      divide(Beancount::Transaction.new(transaction.block.merge(lines: transaction.block[:lines].dup)))
      nil
    rescue Beancount::Transaction::SplitError => e
      e.message
    end

    private

    # With Regla, the row gets the narration that its rule gives: a date code becomes the row's date.
    def dated(fields)
      return fields if pattern.empty? || !fields[:narration]

      fields.merge(narration: Detailer::Rules.dated(fields[:narration], transaction.block[:date]))
    end

    # Splits each part off the FIXME posting, in the order of the form, and gives the line of that posting.
    def divide(transaction)
      index = transaction.postings_to(BeancountDetailer::FIXME).first[:index]
      parts.reverse_each { |account, amount| transaction.split(index, account, amount) }
      index
    end
  end
end
