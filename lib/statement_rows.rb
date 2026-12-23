# frozen_string_literal: true

module Dineritos
  # The rows of a statement page, read from its `.beancount` file, which is what the
  # rules rerun, the edit dialog and fava change; the JSON is frozen at job time. One row
  # per parsed transaction. The source posting is the one on the account, or on one of a
  # Multi's accounts, and gives the amount as the account sees it; the other postings are
  # the classification, and `Expenses:FIXME` among them means unclassified.
  module StatementRows
    module_function

    def read(path, config)
      sources = [config['beancount_account'], *(config['accounts'] || {}).values]
      Beancount::Parser.parse(path).filter_map do |block|
        next unless block[:type] == :transaction

        tx = Beancount::Transaction.new(block)
        row(block[:date], block[:line], tx, sources) if tx.parsed?
      end
    end

    def row(date, line, transaction, sources)
      source, others = split(transaction.postings, sources)
      amount, currency = amount_of(source, others)
      shares = amount ? shares(others, amount, currency) : []
      header(transaction).merge(
        date: date, line: line, source: named(source, sources), amount: amount, currency: currency,
        accounts: others.map { |p| p[:account] },
        postings: others.zip(shares).map { |posting, share| posting(posting, share, currency) },
        **(others.size > 1 && amount ? { shares: shares } : {})
      )
    end

    # The account of the source posting, or nil when it is the one account of the statement,
    # which the page already names. So a row of a Multi has it, and so has a row that never
    # touches the account.
    def named(source, sources) = (source[:account] unless sources.uniq == [source[:account]])

    # The narration counts only when it replaced the bank's description, which is then in source_desc.
    # `cfdi` is the line that names the tax documents of the transaction (CfdiLinks).
    def header(transaction)
      { flag: transaction.flag, description: transaction.description, payee: transaction.payee,
        narration: (transaction.narration if transaction.metadata.key?('source_desc')),
        cfdi: transaction.metadata[CfdiLinks::KEY] }
    end

    # A posting of the classification with its amount in the ledger's sign: its own, or the
    # opposite of its share of the row when the file leaves it out.
    def posting(posting, share, currency)
      { account: posting[:account], amount: posting[:amount] || share&.-@,
        currency: posting[:currency] || currency }
    end

    # For a split: the part of the row's amount that each of `others` takes, in their order and in
    # the sign of the row, so they add up to it. The posting without an amount takes the rest.
    # Nil for a part in another currency, and for the rest when it cannot be known.
    def shares(others, amount, currency)
      known = others.map { |p| -p[:amount] if p[:amount] && p[:currency] == currency }
      gap = others.index { |p| !p[:amount] }
      known[gap] = amount - known.compact.sum if gap && known.one?(&:nil?)
      known
    end

    # [source, the rest]; a transaction with no posting on the account takes its first.
    def split(postings, sources)
      source = postings.find { |p| sources.include?(p[:account]) } || postings.first || {}
      [source, postings - [source]]
    end

    # A source posting with its amount elided takes the opposite of the first priced one.
    def amount_of(source, others)
      return [source[:amount], source[:currency]] if source[:amount]

      priced = others.find { |p| p[:amount] }
      priced ? [-priced[:amount], priced[:currency]] : [nil, nil]
    end

    # { currency => [[debits, sum], [credits, sum]] }, the readout the head shows.
    def totals(rows)
      rows.each_with_object({}) do |row, totals|
        next unless row[:amount]

        sides = (totals[row[:currency]] ||= [[0, BigDecimal('0')], [0, BigDecimal('0')]])
        side = sides[row[:amount].negative? ? 0 : 1]
        side[0] += 1
        side[1] += row[:amount]
      end
    end
  end
end
