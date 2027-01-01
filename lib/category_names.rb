# frozen_string_literal: true

module Dineritos
  # The account of what a person writes in Cuenta of Revisar, among the names of its list. "super" and
  # "luz" are categories, a word that no name has is a new one, and a text with a colon is a full name.
  class CategoryNames
    # A bank, a card and Equity take their full name: a movement there is not what it was for.
    FULL_ONLY = /\A(Assets|Liabilities|Equity):/

    # { name => the words of its path, and of its last part }
    def initialize(names)
      @names = names.to_h { |name| [name, [/\A[^:]*:/, /.*:/].map { |root| words(name.sub(root, '')) }] }
    end

    # A new category is of the side that `amount` says. A text that `unclear` has to answer stays as it is.
    def resolve(text, amount)
      text = text.to_s.strip
      return text if text.empty? || text.include?(':')

      found = match(text)
      return Categories.account(amount.to_f.positive? ? 'Income' : 'Expenses', text) if found.empty?

      found.one? && !found.first.match?(FULL_ONLY) ? found.first : text
    end

    # Why `resolve` left a text.
    def unclear(text)
      found = match(text)
      "«#{text}» puede ser #{found.first(3).join(' o ')}#{' u otra' if found.size > 3}. Escribe el nombre completo."
    end

    private

    # The names that the text says whole, or else the ones where the path or the last part starts with it.
    def match(text)
      typed = words(text)
      return [] if typed.empty?

      whole = @names.select { |_, (path)| path == typed }.keys
      whole.any? ? whole : @names.select { |name, ends| starts?(ends, typed) || payment?(name, typed) }.keys
    end

    def starts?(ends, typed) = ends.any? { |parts| parts.first(typed.size) == typed }

    # "pago tarjeta" is a sentence of CardPayments, in any order, and never a new expense.
    def payment?(name, typed) = !name.include?(':') && (typed - words(name)).empty?

    def words(text) = text.scrub.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase.scan(/[\p{L}\p{Nd}]+/)
  end
end
