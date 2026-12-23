# frozen_string_literal: true

require 'date'

module Dineritos
  # Estado de resultados, Balance general and Diario over the whole ledger. Reopens App.
  class App
    helpers do
      # Report figures, display only: no sign on positives. A table cell blanks a
      # zero; a `<data>` line next to its currency shows 0.00.
      def figure(amount) = amount.zero? ? '' : datum(amount)
      def datum(amount) = money(amount).delete_prefix('+')

      # The pull button returns to the report it sits on. Nothing else is honoured.
      def report_back
        params[:back] if %w[/reports/income /reports/balance /journal].include?(params[:back])
      end

      def ledger_head
        self.class.repo.head
      rescue LedgerRepo::Error
        nil
      end

      # /accounts/<Key>/<YYMM> for a row from `accounts/<Key>/<Key> YYMM.beancount`,
      # the layout Statement writes; nil for transactions.beancount (inline txns).
      def journal_statement_link(file)
        match = %r{accounts/([^/]+)/\1 (\d{4})\.beancount\z}.match(file.to_s)
        "/accounts/#{Rack::Utils.escape_path(match[1])}/#{match[2]}" if match
      end

      # Each segment of an account links to the journal of that prefix, same
      # period and currency: Expenses:Food:Coffee is three links, and a long name may
      # wrap after a colon. HTML, escaped here.
      def account_links(account, period)
        parts = account.split(':')
        parts.each_index.map do |i|
          href = "/journal?account=#{Rack::Utils.escape(parts[..i].join(':'))}&#{report_query(period, filter: false)}"
          %(<a href="#{Rack::Utils.escape_html(ledger_path(href))}">#{Rack::Utils.escape_html(parts[i])}</a>)
        end.join(':<wbr>')
      end

      # `key=value`, URL-escaped, or nil when the param is absent or blank.
      def query_param(key)
        "#{key}=#{Rack::Utils.escape(params[key])}" unless params[key].to_s.empty?
      end
    end

    helpers do
      # `?period=` picks the span (see Period); anything else means the current year.
      # The block gets the period and returns the flat rows. A Reports::Error renders
      # the same page with the message, like an S3 failure on an account page.
      def report_locals
        today = Date.today
        first = self.class.reports.first_date
        period = report_period(first || today, today)
        flat = yield(period)
        { period: period, first: first || today, today: today, error: nil, empty: first.nil?, flat: flat,
          **report_sections(Reports.tree(flat, sort: report_sort)) }
      rescue Reports::Error => e
        status 502
        { period: report_period(today, today), first: today, today: today, error: e.message, empty: false, flat: {},
          **report_sections([]) }
      end

      # Everything in MXN unless `?mxn=0`. The toolbar links carry the choice.
      def mxn? = params[:mxn] != '0'
    end

    helpers do
      # `mxn:` lets the currency tabs pick the other choice. The chart is the page's own, like mxn: a link
      # to another page passes `chart: nil`. The journal filter (account, q, sort) rides only between
      # journal pages: a link to a report drops it, so it never leaks into another page. A report's sort
      # rides between the two reports; a link into the journal passes `sort: nil`.
      def report_query(period, mxn: mxn?, filter: journal?, chart: params[:chart], sort: page_sort)
        parts = ["period=#{period.param}"]
        parts << 'mxn=0' unless mxn
        parts += [query_param(:account), query_param(:q)] if filter
        parts << chart_param(chart)
        parts << sort_param(sort) if sort && (filter || !journal?)
        parts.compact.join('&')
      end

      def report_period(first, today)
        Period.parse(params[:period], first: first, today: today) || Period.of(today, :year)
      end

      # With no rows there is still one column, MXN, so an empty table reads 0.00.
      def report_sections(rows)
        seen = rows.flat_map { |row| row[:amounts].keys }.uniq.sort
        { sections: rows.group_by { |row| row[:name][/\A[^:]+/] }, currencies: seen.empty? ? ['MXN'] : seen }
      end
    end

    get '/reports' do
      redirect '/reports/income'
    end

    # Production reads the droplet's clone, which only pulls at the start of a
    # job. This brings in what the laptop pushed. A conflict aborts and shows.
    post '/ledger/pull' do
      self.class.pull
      redirect "#{report_back || '/reports/income'}?pull=ok", 303
    rescue LedgerRepo::Error => e
      redirect "#{report_back || '/reports/income'}?pull=#{Rack::Utils.escape(e.message)}", 303
    end

    get '/reports/income' do
      rows = report_locals { |period| self.class.reports.income(period.from, period.to, mxn: mxn?) }
      erb :report_income, locals: rows.merge(chart: diagram? && sankey_data(rows[:flat], rows[:period]))
    end

    # A snapshot at the end of the period, or today while it is still running.
    get '/reports/balance' do
      rows = report_locals { |period| self.class.reports.balance([period.to, Date.today].min, mxn: mxn?) }
      erb :report_balance, locals: rows.merge(chart: diagram? && icicle_data(rows[:flat], rows[:period]))
    end

    # One row per posting, behind the report figures. `account` reaches the
    # query builder only after this check: the trust boundary for `?account=`.
    get '/journal' do
      account = params[:account].to_s
      halt 404 unless account.match?(/\A[A-Za-z0-9:-]*\z/)

      today = Date.today
      sign = Reports.money_sign(account)
      begin
        first = self.class.reports.first_date
        period = report_period(first || today, today)
        index = journal_index(account, period, sign)
        options = chart_options(index, account)
        name = chart_name(options)
        opening = journal_opening(index, account, period, name, sign)
        rows = journal_page_rows(index, account, period, journal_balances(account, period))
      rescue Reports::Error => e
        # first_date can be the call that fails (no rledger), so `first` and `period` may be unset here.
        status 502
        period ||= report_period(today, today)
        index = rows = []
        options = name = opening = nil
        error = e.message
      end
      chart = name && chart_data(index, period, today, sign, name).merge(chart_opening(opening, sign))
      erb :journal, locals: { period: period, first: first || today, today: today, error: error, empty: first.nil?,
                              account: account, rows: rows, count: index.size, running: running_balance?(account),
                              sign: sign, total: journal_total(index), options: options, chart: chart }
    end
  end
end
