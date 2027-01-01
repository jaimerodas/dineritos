# frozen_string_literal: true

module Dineritos
  # The first categories of a ledger: a common list that the person edits before it is used.
  module Categories
    STARTER = {
      'Expenses' => ['Súper', 'Restaurantes y cafés', 'Renta', 'Luz, agua y gas', 'Teléfono e internet', 'Transporte',
                     'Salud', 'Ropa y compras', 'Suscripciones', 'Salidas y diversión', 'Viajes',
                     'Comisiones del banco', 'Otros gastos'],
      'Income' => ['Sueldo', 'Intereses y rendimientos', 'Otros ingresos']
    }.freeze
    # Before any transaction, so no older statement comes before it.
    OPENED_ON = Date.new(2000, 1, 1)

    module_function

    # A ledger that rledger can read, with no account to classify a movement.
    def missing?
      LedgerFiles.all.any? &&
        (LedgerAccounts.active - [BeancountDetailer::FIXME]).none? { |name| name.start_with?(*STARTER.keys) }
    rescue LedgerFiles::Unsafe
      false
    end

    # What a movement can be, without the accounts that the app writes to on its own.
    def all
      LedgerAccounts.active.grep(/\A(Expenses|Income|Equity):/) -
        [BeancountDetailer::FIXME, OpeningBalance::EQUITY, CardPayments::AWAY]
    end

    # "Luz, agua y gas" → "Expenses:Luz-agua-y-gas".
    def account(kind, name)
      words = name.scrub.unicode_normalize(:nfc).scan(/[\p{L}\p{Nd}]+/).join('-')
      "#{kind}:#{words[0]&.upcase}#{words[1..]}"
    end
  end
end
