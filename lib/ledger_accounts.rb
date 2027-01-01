# frozen_string_literal: true

module Dineritos
  # The accounts a posting can use, for the autocomplete and the new-account form, and the
  # payees that the ledger already uses, for the payee fields.
  module LedgerAccounts
    OPEN = /^\d{4}-\d{2}-\d{2} open (\S+)/
    # An `open` with one currency and no booking method: an account of lots ("FIFO") is bought at a cost.
    ONE_CURRENCY = /^\d{4}-\d{2}-\d{2} open (\S+)[ \t]+([A-Z][A-Z0-9._'-]*)[ \t]*(?:;.*)?$/
    CLOSE = /^(\d{4}-\d{2}-\d{2}) close (\S+)/
    # The first of two strings in a transaction's header.
    PAYEE = /^\d{4}-\d{2}-\d{2}[ \t]+(?:[*!]|txn)[ \t]+"((?:[^"\\]|\\.)*)"[ \t]+"/

    # Opened and not closed: a name only a rule uses, or a closed account, would fail the
    # ledger check. ponytail: an account closed and opened again counts as closed.
    def self.active
      (text.scan(OPEN).flatten - closed.keys).uniq.sort
    end

    # { account => the one currency that it takes }, for the accounts that take only one.
    def self.currencies = text.scan(ONE_CURRENCY).to_h

    # { account => the date of its `close` }.
    def self.closed = text.scan(CLOSE).to_h { |date, account| [account, date] }

    # A name that a save can open: one that Beancount takes and that the ledger never opened. A
    # closed account cannot open again. The name goes into an `open` line, so this is its check.
    def self.openable?(account, active = self.active, closed = self.closed)
      account.match?(NewAccount::BEANCOUNT_ACCOUNT) && !active.include?(account) && !closed.key?(account)
    end

    # The two messages of an account that cannot take a posting: Revisar's and the ledger check's.
    def self.missing(account) = "No existe #{noun(account)} #{account}"
    def self.closed_on(account, date) = "#{noun(account).capitalize} #{account} se cerró el #{date}"
    def self.noun(account) = account.start_with?('Expenses:', 'Income:') ? 'la categoría' : 'la cuenta'

    # Each payee once, the most used first: a <datalist> shows them in this order.
    def self.payees
      text.scan(PAYEE).map { |(payee)| Beancount::Quoting.unescape(payee) }.reject(&:empty?)
          .tally.sort_by { |payee, count| [-count, payee] }.map(&:first)
    end

    # The files that rledger reads. A ledger that LedgerFiles refuses offers none: the badge says why.
    def self.text
      LedgerFiles.all.map { |f| File.read(f) }.join("\n")
    rescue LedgerFiles::Unsafe
      ''
    end
  end
end
