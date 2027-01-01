# frozen_string_literal: true

module Dineritos
  # The account that a PDF is from, when the ledger has none for it: what the classifier read, or the
  # person corrected. The person sees a bank, a type and a name. The rest of the account follows.
  class FoundAccount
    # label is the type for a person, noun goes in the name, and root starts the Beancount account.
    Kind = Data.define(:label, :noun, :root)
    KINDS = { 'debit' => Kind.new('Cuenta de débito', 'débito', 'Assets'),
              'credit_card' => Kind.new('Tarjeta de crédito', 'tarjeta', 'Liabilities') }.freeze
    # A statement with a prompt of its own, by bank and type. Any other has the default one.
    PROMPTS = { %w[bbva debit] => 'bbva' }.freeze

    attr_reader :issuer, :kind, :digits

    def self.of(answer) = new(*(answer || {}).values_at('issuer', 'kind', 'last_digits'))

    # From a model or a form, so each part keeps only what an account key and a description can hold.
    def initialize(issuer, kind, digits)
      @issuer = issuer.to_s.scrub.gsub(/[^\p{L}\p{N}._-]+/, ' ').strip[0, 40]
      @kind = kind if KINDS.key?(kind)
      @digits = digits.to_s.scrub.delete('^0-9')[/\d{4}\z/]
    end

    # An investment is not here: it needs more accounts than one.
    def known? = !kind.nil? && !issuer.empty?

    def label = KINDS.fetch(kind).label

    # "BBVA tarjeta", and "BBVA tarjeta-1234" for a second one.
    def name
      name = "#{issuer} #{KINDS.fetch(kind).noun}"
      digits && Config.accounts.key?(name) ? "#{name}-#{digits}" : name
    end

    # Without the digits nobody knows: a person can have two cards of one bank. The model can call one
    # bank "Plata" and "Banco Plata", so one word in common is enough.
    def same?(other)
      known? && !digits.nil? && [kind, digits] == [other.kind, other.digits] && words.intersect?(other.words)
    end

    # The description of an account that came from here says its digits, and these are others. The
    # model matches a second card of the bank to the first one, whatever the prompt says.
    def other_than?(description)
      theirs = description.to_s[/termina en (\d{4})\z/, 1]
      !theirs.nil? && !digits.nil? && theirs != digits
    end

    # What NewAccount.parse! takes. `period` is the one of its first statement, which moves the `open`
    # to its own first day. Without a name, the account has its own.
    def values(name, period)
      name = self.name if name.to_s.empty?
      { 'key' => name, 'description' => description,
        'beancount_account' => Categories.account(KINDS.fetch(kind).root, name), 'cutoff_day' => '',
        'openai_prompt_type' => PROMPTS.fetch([issuer.downcase, kind], 'default'),
        'opened_on' => Date.strptime(period, '%y%m').iso8601 }
    end

    # What the classifier reads to tell this account, and what `other_than?` reads back.
    def description = [label, issuer, ("termina en #{digits}" if digits)].compact.join(', ')

    protected

    def words = issuer.downcase.split
  end
end
