# frozen_string_literal: true

require 'date'

module Frijolero
  # The dollar rate of each closed month as a `price USD` line in the ledger: the FIX of Banco
  # de México, on the last day of the month. A statement's job writes the missing ones before
  # its commit, so nobody types them. A statement never fails for a rate: the next job tries again.
  module DollarRates
    URL = 'https://www.banxico.org.mx/SieAPIRest/service/v1'
    FIX = 'SF43718'
    PRICE = /^(\d{4}-\d{2}-\d{2})\s+price\s+USD\s+[\d.,]+\s+MXN\b/
    ENTRY = /^(\d{4}-\d{2}-\d{2})\s+[*!]/
    DOLLARS = /\d\s+USD\b/

    module_function

    def update(today: Date.today)
      token = ENV.fetch('BANXICO_TOKEN', '').strip
      write(token, today) unless token.empty?
    rescue StandardError => e
      Log.puts "✗ Sin tipo de cambio de Banxico: #{e.message}"
    end

    def write(token, today)
      files = LedgerFiles.all
      months = missing(files.map { |file| File.read(file) }.join("\n"), today)
      return if months.empty?

      lines = lines(months, fix(months.first - 10, months.last, token))
      append(files, lines)
      lines.each { |line| Log.puts "Tipo de cambio: #{line}" }
    end

    # The last days of the closed months after the last price, or from the first transaction
    # when there is none. A price of the day before the last one counts for its month: people
    # date it on the 30th.
    def missing(text, today)
      return [] unless text.match?(DOLLARS)

      last = text.scan(PRICE).flatten.max
      start = last ? Date.iso8601(last) + 2 : text.scan(ENTRY).flatten.min&.then { |day| Date.iso8601(day) }
      return [] unless start

      (start...today).select { |day| day.next_day.day == 1 }
    end

    # {date => rate} of the days with a rate. Banxico answers dates as 30/09/2026.
    def fix(from, to, token)
      answer = LLM::Transport.new(base_url: URL, read_timeout: 15,
                                  headers: { 'Bmx-Token' => token, 'Accept' => 'application/json' })
                             .get("/series/#{FIX}/datos/#{from.iso8601}/#{to.iso8601}")
      rows = answer.dig('bmx', 'series', 0, 'datos') || []
      rows.select { |row| row['dato'].to_s.match?(/\A\d+\.\d+\z/) }
          .to_h { |row| [Date.strptime(row['fecha'], '%d/%m/%Y'), row['dato']] }
    end

    # A month that ends on a weekend or a holiday takes the last rate before it.
    def lines(months, rates)
      months.map do |month|
        day = rates.keys.grep((month - 10)..month).max
        raise "no hay FIX para #{month.iso8601}" unless day

        "#{month.iso8601} price USD  #{rates[day]} MXN"
      end
    end

    # prices.beancount only when the ledger includes it: rledger reads no other file, so each job
    # would write the same lines again.
    def append(files, lines)
      file = files.find { |path| File.basename(path) == 'prices.beancount' } || Config.main_file
      text = File.read(file)
      File.write(file, "#{"\n" unless text.empty? || text.end_with?("\n")}#{lines.join("\n")}\n", mode: 'a')
    end
  end
end
