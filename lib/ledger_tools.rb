# frozen_string_literal: true

require 'date'
require 'yaml'

module Dineritos
  # The tools of /api/mcp: what Claude reads of the current ledger. None of them writes.
  # An answer is text, CSV where it has rows. Every amount keeps the sign of the ledger
  # (income, debts and equity are negative), so a figure of one tool adds up with a figure
  # of another. A refusal is an ArgumentError, and the model reads its message.
  module LedgerTools
    # Each tool as `tools/list` gives it. A name there is a method here.
    TOOLS = YAML.load_file(File.join(__dir__, 'ledger_tools.yml')).freeze
    # claude.ai takes about 150,000 characters in one answer. An answer over the cap is
    # cut at a line, and its last line says so.
    MAX_BYTES = 100_000
    # Transactions in one page of `movimientos`.
    PAGE = 500
    # The same accounts as /journal?account=: the value goes into a query.
    ACCOUNT = /\A[\p{L}\p{Nd}:-]+\z/

    module_function

    # The text of one tool. Only a name of TOOLS gets to `send`.
    def call(name, arguments)
      raise ArgumentError, "No existe la herramienta #{name}" unless TOOLS.any? { |tool| tool['name'] == name }

      text = send(name, arguments.is_a?(Hash) ? arguments : {})
      return text if text.bytesize <= MAX_BYTES

      kept = text.byteslice(0, MAX_BYTES).scrub('')
      "#{kept[0..(kept.rindex("\n") || -1)]}[Cortado: van #{MAX_BYTES} de #{text.bytesize} bytes. Pide menos: " \
        'menos días, otra página, o una consulta que agrupe.]'
    end

    def contexto(_arguments)
      ["Hoy es #{Date.today.iso8601}. Ledger: #{Ledger.current.name}.",
       'Las cuentas con estados de cuenta. Los datos de cada una llegan hasta el cierre de su último estado:',
       csv([%w[clave cuenta descripcion datos_hasta cerrada]] + statement_accounts),
       'Todas las cuentas, con su primer y su último movimiento:',
       Reports.run('SELECT account AS cuenta, MIN(date) AS primero, MAX(date) AS ultimo, COUNT(*) AS movimientos ' \
                   'GROUP BY account ORDER BY account', format: 'csv')].join("\n")
    end

    def resultados(arguments)
      amounts(Reports.income(*dates(arguments)))
    end

    def balance(arguments)
      amounts(Reports.balance(arguments['fecha'] ? date(arguments['fecha']) : Date.today))
    end

    # The index picks and orders the transactions, and the page then reads only its own,
    # whole, as the journal page does.
    def movimientos(arguments)
      account = account(arguments['cuenta'])
      from, to = dates(arguments)
      index = in_order(Reports.journal_index(account, from, to, text: arguments['texto']))
      number, last, ids = page_of(index, arguments['pagina'])
      "Página #{number} de #{last}, #{index.size} transacciones.\n#{page(Reports.journal(account, from, to, ids: ids))}"
    end

    # [page number, last page, ids of that page]. A number outside the pages is the nearest one.
    def page_of(index, asked)
      pages = index.map { |entry| entry[:id] }.each_slice(PAGE).to_a
      last = [pages.size, 1].max
      number = asked.to_i.clamp(1, last)
      [number, last, pages.fetch(number - 1, [])]
    end

    def account(value)
      return value if value.to_s.match?(ACCOUNT)

      raise ArgumentError, 'cuenta: una cuenta de Beancount, por ejemplo Expenses'
    end

    def page(transactions)
      csv([%w[fecha beneficiario descripcion cuenta monto moneda otras_cuentas]] +
          in_order(transactions).flat_map { |transaction| postings(transaction) })
    end

    # ponytail: no timeout. BQL has no join, so a query is a few passes over a ledger of at
    # most 4 MB (LedgerFiles::MAX_BYTES), and it holds the ledger's lock for that long. Add
    # a timeout if rledger gets joins.
    def consulta(arguments)
      bql = arguments['bql'].to_s.strip
      raise ArgumentError, 'Solo consultas que empiezan con SELECT' unless bql.match?(/\ASELECT\b/i)

      Reports.run(bql, format: 'csv')
    end

    # [key, accounts, description, closing date of the last statement, closed].
    def statement_accounts
      Config.accounts.map do |key, config|
        accounts = config['accounts']&.values || [config['beancount_account']]
        [key, accounts.join(' '), config['description'], data_until(key, config), config['closed'] ? 'sí' : 'no']
      end
    end

    def data_until(key, config)
      period = Config.statement_periods(key).last
      period && AccountConfig.closing(period, config['cutoff_day'])
    rescue Errno::ENOENT # no statement yet, so no directory
      nil
    end

    def in_order(transactions) = transactions.sort_by { |transaction| [transaction[:date], transaction[:id]] }

    # One row for each posting of the transaction under the account that was asked for.
    def postings(transaction)
      matched, others = transaction[:postings].partition { |posting| posting[:matched] }
      start = transaction.values_at(:date, :payee, :narration)
      others = others.map { |posting| posting[:account] }.uniq.join(' ')
      matched.flat_map do |posting|
        posting[:amount].map { |currency, number| [*start, posting[:account], money(number), currency, others] }
      end
    end

    # {account => {currency => number}} as CSV, by account.
    def amounts(by_account)
      rows = by_account.sort.flat_map do |account, sums|
        sums.map { |currency, number| [account, money(number), currency] }
      end
      csv([%w[cuenta monto moneda]] + rows)
    end

    def money(number) = number.round(2).to_s('F')

    def dates(arguments)
      raise ArgumentError, 'Falta desde' unless arguments['desde']

      [date(arguments['desde']), arguments['hasta'] ? date(arguments['hasta']) : Date.today]
    end

    # A Date, so nothing of the request reaches a query unparsed.
    def date(value)
      Date.iso8601(value.to_s)
    rescue Date::Error
      raise ArgumentError, "No es una fecha AAAA-MM-DD: #{value}"
    end

    def csv(rows)
      rows.map do |row|
        row.map { |value| value.to_s.match?(/[",\r\n]/) ? %("#{value.to_s.gsub('"', '""')}") : value.to_s }.join(',')
      end.join("\n")
    end
  end
end
