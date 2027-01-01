# frozen_string_literal: true

module Dineritos
  # The first page of a ledger: what waits for the person, then the net worth and the year in
  # words. Reopens App; Dashboard has the statuses.
  class App
    # The statements that wait, by what the person does with each.
    HOME_ORDER = %i[missing failed review unbalanced running].freeze

    # What a sentence says of a corrida and of an upload. Subidas and Cuentas have the short words.
    HOME_JOBS = JOB_STATUS.merge('running' => 'procesándose', 'failed' => 'falló al procesarse').freeze
    SAME_STATEMENT = 'hay otro PDF del mismo estado de cuenta'
    HOME_UPLOADS = { classifying: 'clasificando', ready: 'por confirmar', error: 'no se pudo leer',
                     failed: HOME_JOBS['failed'], unknown: 'falta decir de qué cuenta y mes es',
                     found: 'es de una cuenta nueva',
                     exists: 'ya está en el ledger', repeated: SAME_STATEMENT, busy: SAME_STATEMENT }.freeze

    class << self
      def home_figures(today) = kept(:home, today) { HomeFigures.new(reports, today) }
    end

    helpers do
      # Each thing that waits: [glyph, words, note, path].
      def home_lines(transfers, cards = 0)
        uploads = dashboard.uploads.map { |upload| upload_line(upload) }
        categories_lines + statement_lines + uploads + cards_lines(cards) + transfers_lines(transfers) + errors_lines
      end

      def statement_lines
        found = dashboard.unfinished.group_by(&:last).values_at(*HOME_ORDER).compact.flatten(1)
        found.map { |statement| statement_line(*statement) } + gap_lines
      end

      def statement_line(row, period, status)
        name = home_name(row.account, period)
        base = statement_url(row, period)
        case status
        when :missing then ['missing', "Falta #{name}", closed_note(row, period), '/upload']
        when :review then review_line(row, name, row.unclassified[period], base)
        when :unbalanced then unbalanced_line(name, row.balance_errors[period], base)
        else job_line(name, dashboard.job(row.account, period))
        end
      end

      def transfers_lines(transfers)
        return [] if transfers.empty?

        amounts = transfers.map { |currency, amount| "#{datum(amount)} #{currency}" }
        [['missing', "Transferencias sin pareja: #{amounts.join(', ')}", nil,
          "/journal?account=#{Rack::Utils.escape(CardPayments::TRANSFERS)}&period=all"]]
      end
    end

    helpers do
      # A failed balance waits for Revisar, but not when a month is missing or the PDF was misread:
      # until that is fixed, the net worth is wrong.
      def gap_lines
        dashboard.rows.flat_map do |row|
          waiting = row.balance_errors.select { |period, e| row.statuses[period] == :review && balance_reason(e) }
          waiting.map do |period, error|
            unbalanced_line(home_name(row.account, period), error, statement_url(row, period))
          end
        end
      end
    end

    helpers do
      # One line for the errors that no statement of the list answers for.
      def errors_lines
        count = ((ledger_errors || []) - dashboard.rows.flat_map { |row| row.balance_errors.values }).size
        return [] if count.zero?

        [['missing', count == 1 ? 'Un error en el ledger' : "#{count} errores en el ledger", nil, '/errors']]
      end

      # An investment has no Revisar: its statement says what to fix.
      def review_line(row, name, count, base)
        words = "#{name}: #{count} #{count == 1 ? 'movimiento' : 'movimientos'} por revisar"
        ['missing', words, nil, rules?(row.account) ? "#{base}/review" : base]
      end

      # The gap is the amount to look for in the PDF, or in the statement that is missing before it.
      def unbalanced_line(name, error, base)
        words = "#{name}: el saldo no cuadra por #{balance_difference(error)}"
        missing = missing_months(error)
        return ['missing', "#{words} porque #{missing}", nil, '/upload'] if missing

        ['missing', [words, misread(error)].compact.join(' porque '), nil, base]
      end

      def job_line(name, job)
        [job.status, "#{name}: #{HOME_JOBS.fetch(job.status)}", nil, "/jobs/#{job.id}"]
      end

      def upload_line(upload)
        item = upload.item
        name = item.label ? home_name(item.account, item.period) : item.filename
        note = arrived_note(item.added_at) if upload.status == :ready
        [INBOX_STATUS[upload.status].first, "#{name}: #{HOME_UPLOADS.fetch(upload.status)}", note, '/inbox']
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

      # An amount of the sentences, with the page behind it.
      def amount_link(path, amount, after = nil)
        %(<a href="#{h(ledger_path(path))}">#{[datum(amount), after].compact.join(' ')}</a>)
      end

      def statement_url(row, period) = "/accounts/#{Rack::Utils.escape_path(row.account)}/#{period}"

      # '3 oct'.
      def short_day(date) = "#{date.day} #{Period::MONTHS[date.month - 1][0, 3]}"
    end

    # Without rledger, or with a ledger that it refuses, the page still says what waits.
    get '/' do
      figures = self.class.home_figures(Date.today)
      erb :dashboard, locals: { lines: home_lines(figures.transfers, figures.cards), figures: figures, error: nil }
    rescue Reports::Error => e
      erb :dashboard, locals: { lines: home_lines({}), figures: nil, error: e.message }
    end
  end
end
