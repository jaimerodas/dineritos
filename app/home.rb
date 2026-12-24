# frozen_string_literal: true

module Dineritos
  # The first page of a ledger: what waits for the person, then the net worth and the year in
  # words. Reopens App; Dashboard has the statuses.
  class App
    # The statements that wait, by what the person does with each.
    HOME_ORDER = %i[missing failed review unbalanced running].freeze

    # What the sentences say. `worth` and `year` are the rows of Reports, and `transfers` is what
    # lacks its other side, {currency => amount}.
    Figures = Data.define(:worth, :year, :transfers) do
      def net = pesos(worth.values)
      def earned = -pesos(root('Income'))
      def spent = pesos(root('Expenses'))
      def left = earned - spent
      def unpriced = (worth.values + year.values).flat_map(&:keys).uniq - ['MXN']
      def empty? = worth.empty? && year.empty?

      private

      def root(name) = year.select { |account, _| account.start_with?(name) }.values
      def pesos(amounts) = Reports.total(amounts)['MXN'] || BigDecimal('0')
    end

    class << self
      # The same sums as Patrimonio today and as Estado de resultados of this year.
      def home_figures(today)
        kept(:home, today) do
          transfers = reports.opening(Dashboard::TRANSFERS, today + 1, today, mxn: false)
          Figures.new(worth: reports.worth(today), transfers: transfers.reject { |_, amount| amount.zero? },
                      year: reports.income(Date.new(today.year), Date.new(today.year, 12, 31)))
        end
      end
    end

    helpers do
      # Each thing that waits: [glyph, words, note, button, path].
      def home_lines(transfers)
        found = dashboard.unfinished.group_by(&:last).values_at(*HOME_ORDER).compact.flatten(1)
        lines = found.map { |statement| statement_line(*statement) }
        lines += dashboard.uploads.map { |upload| upload_line(upload) }
        lines << transfers_line(transfers) if transfers.any?
        lines
      end

      def statement_line(row, period, status)
        name = home_name(row.account, period)
        base = "/accounts/#{Rack::Utils.escape_path(row.account)}/#{period}"
        case status
        when :missing then ['missing', "Falta #{name}", closed_note(row, period), 'Subir PDF', '/upload']
        when :review then review_line(row, name, row.unclassified[period], base)
        when :unbalanced then unbalanced_line(name, row.balance_errors[period], base)
        else job_line(name, dashboard.job(row.account, period))
        end
      end

      def transfers_line(transfers)
        amounts = transfers.map { |currency, amount| "#{datum(amount)} #{currency}" }
        ['missing', "Transferencias sin pareja: #{amounts.join(', ')}", 'Falta un lado, o los montos no son iguales',
         'Ver', "/journal?account=#{Rack::Utils.escape(Dashboard::TRANSFERS)}&period=all"]
      end
    end

    helpers do
      # An investment has no Revisar: its statement says what to fix.
      def review_line(row, name, count, base)
        note = count == 1 ? 'Un movimiento sin cuenta' : "#{count} movimientos sin cuenta"
        step = rules?(row.account) ? ['Revisar', "#{base}/review"] : ['Ver', base]
        ['missing', "#{name}: #{count} por revisar", note, *step]
      end

      # The gap is the amount to look for in the PDF.
      def unbalanced_line(name, error, base)
        ['missing', "#{name}: el saldo no cuadra por #{balance_difference(error)}", nil, 'Ver', base]
      end

      def job_line(name, job)
        [job.status, "#{name}: #{job_status(job.status)}", nil, 'Ver corrida', "/jobs/#{job.id}"]
      end

      def upload_line(upload)
        item = upload.item
        glyph, word = INBOX_STATUS[upload.status]
        name = item.label ? home_name(item.account, item.period) : item.filename
        button = upload.status == :ready ? 'Confirmar' : 'Ver'
        [glyph, "#{name}: #{word}", arrived_note(item.added_at), button, '/inbox']
      end
    end

    helpers do
      # 'AMEX diciembre', and the year too when the month is not one of the two of Cuentas.
      def home_name(account, period)
        month = period_name(period)
        "#{account} #{dashboard.periods.include?(period) ? month.split.first : month}"
      end

      # 'Cortó el 20 dic, hace 4 días'.
      def closed_note(row, period)
        date = AccountConfig.closing(period, row.cutoff_day)
        days = (Date.today - date).to_i
        ago = { 0 => 'hoy', 1 => 'ayer' }.fetch(days, "hace #{days} días")
        "Cortó el #{short_day(date)}, #{ago}"
      end

      def arrived_note(time)
        day = time.to_date == Date.today ? 'hoy' : "el #{short_day(time)}"
        "Llegó #{day} a las #{time.strftime('%H:%M')}"
      end

      # '3 oct'.
      def short_day(date) = "#{date.day} #{Period::MONTHS[date.month - 1][0, 3]}"
    end

    # Without rledger, or with a ledger that it refuses, the page still says what waits.
    get '/' do
      figures = self.class.home_figures(Date.today)
      erb :dashboard, locals: { lines: home_lines(figures.transfers), figures: figures, error: nil }
    rescue Reports::Error => e
      erb :dashboard, locals: { lines: home_lines({}), figures: nil, error: e.message }
    end
  end
end
