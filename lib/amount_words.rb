# frozen_string_literal: true

module Dineritos
  # An amount in Spanish words, as a printed invoice states its total:
  # 'Mil cuarenta y cuatro pesos 00/100 M.N.'. A number here always goes before a noun, so
  # 'uno' is 'un': 'veintiún mil', 'treinta y un pesos'.
  module AmountWords
    SMALL = %w[cero un dos tres cuatro cinco seis siete ocho nueve diez once doce trece catorce quince dieciséis
               diecisiete dieciocho diecinueve veinte veintiún veintidós veintitrés veinticuatro veinticinco
               veintiséis veintisiete veintiocho veintinueve].freeze
    TENS = %w[_ _ _ treinta cuarenta cincuenta sesenta setenta ochenta noventa].freeze
    HUNDREDS = %w[_ ciento doscientos trescientos cuatrocientos quinientos seiscientos setecientos ochocientos
                  novecientos].freeze

    # `micros` is millionths of the currency, rounded here to cents. Pesos have their noun,
    # and any other currency its code: 'Mil 00/100 USD'.
    def self.of(micros, currency)
      units, cents = ((micros + 5_000) / 10_000).divmod(100)
      amount = "#{words(units).capitalize} #{noun(units) if currency == 'MXN'}"
      "#{amount}#{format('%02d', cents)}/100 #{currency == 'MXN' ? 'M.N.' : currency}"
    end

    def self.words(number)
      return hundreds(number) if number < 1000

      size, one, many = number < 1_000_000 ? [1000, 'mil', 'mil'] : [1_000_000, 'un millón', 'millones']
      count = number / size
      with(count == 1 ? one : "#{words(count)} #{many}", number % size)
    end

    def self.hundreds(number)
      return SMALL[number] if number < 30
      return number == 100 ? 'cien' : with(HUNDREDS[number / 100], number % 100) if number >= 100

      tens, unit = number.divmod(10)
      unit.zero? ? TENS[tens] : "#{TENS[tens]} y #{SMALL[unit]}"
    end

    # 'un millón de pesos', 'un peso'.
    def self.noun(units)
      "#{'de ' if units.positive? && (units % 1_000_000).zero?}#{units == 1 ? 'peso' : 'pesos'} "
    end

    def self.with(head, rest) = rest.zero? ? head : "#{head} #{words(rest)}"
    private_class_method :with, :hundreds, :noun
  end
end
