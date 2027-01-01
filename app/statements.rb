# frozen_string_literal: true

require 'digest'

module Dineritos
  # Statement page and its actions. Reopens App to keep app.rb a table of contents.
  class App
    # Matched on escaped text: a string is `&quot;…&quot;`, and a comment needs a space or a line start before
    # the `;` because entities end in one. The order matters: a string swallows what it holds.
    BEANCOUNT_TOKEN = /
      (?<head>^\d{4}-\d{2}-\d{2}\ \S+)
      | (?<comment>(?<!\S);.*)
      | (?<string>&quot;.*?&quot;)
      | (?<account>(?:Assets|Liabilities|Equity|Income|Expenses)(?::[\p{L}\p{Nd}_-]+)+)
      | (?<amount>-?\d[\d,]*(?:\.\d+)?\ [A-Z][A-Z0-9._-]*)
    /x

    # The period segment is four digits, so /accounts/<Key>/config and /rules never land here.
    PERIOD = { mustermann_opts: { capture: { yymm: /\d{4}/ } } }.freeze
    # The statement's views: `view` is only beancount or review and `action` only edit, so …/pdf
    # and the other routes under a period never land on the statement page.
    STATEMENT_VIEWS = { mustermann_opts: { capture: { yymm: /\d{4}/, view: %w[beancount review], action: 'edit' } } }
                      .freeze

    helpers do
      # Beancount text → one `span.line#L<n>` per line, colored, split on "\n" with the trailing
      # empty one kept, as editor.js does. The lines of a directive with an error get `.err`.
      def beancount_html(text, errors = [])
        lines = text.empty? ? [''] : text.split("\n", -1)
        lines.zip(error_lines(lines, errors)).each_with_index.map do |(line, error), i|
          title = error && %( title="#{h("#{error[:code]} #{error[:message]}")}")
          %(<span class="line#{' err' if error}" id="L#{i + 1}"#{title}>#{beancount_line(line)}</span>)
        end.join
      end
    end

    helpers do
      # One line → HTML with a span per date, flag, account and amount. Display only.
      # A line that matches nothing is just escaped text, so a hand edit never breaks the page.
      def beancount_line(text)
        Rack::Utils.escape_html(text).gsub(BEANCOUNT_TOKEN) do
          m = Regexp.last_match
          kind = m.names.find { |n| m[n] }
          kind == 'head' ? beancount_head(m[:head]) : beancount_span(kind, m[0])
        end
      end

      def beancount_head(head)
        date, flag = head.split(' ', 2)
        %(<span class="bc-date">#{date}</span> <span class="bc-flag#{' bc-warn' if flag == '!'}">#{flag}</span>)
      end

      # Strings are matched so that an account or a `;` inside a narration stays plain.
      def beancount_span(kind, text)
        klass = case kind
                when 'string' then return text
                when 'account' then text.start_with?('Expenses:FIXME') ? 'bc-account bc-fixme' : 'bc-account'
                when 'amount' then text.start_with?('-') ? 'debit' : 'credit'
                else "bc-#{kind}"
                end
        %(<span class="#{klass}">#{text}</span>)
      end

      # The two files a processed statement leaves in the ledger.
      def statement_paths(account, period)
        { json: Config.statement_path(account, period, 'json'),
          beancount: Config.statement_path(account, period, 'beancount') }
      end
    end

    # One URL per view, so a reload or a link lands on the view it names: Ver at /accounts/<Key>/<YYMM>,
    # Editar at …/beancount/edit, and Revisar, the unclassified rows as one form, at …/review.
    get '/accounts/:account/:yymm(/:view(/:action)?)?', STATEMENT_VIEWS do
      account = params[:account]
      period = params[:yymm]
      halt 404, 'Cuenta desconocida' unless Config.accounts.key?(account)
      # The period menu submits ?period= to the page it is on, and lands on the same view of that statement.
      # The read-only …/beancount gave way to the editor, so a bookmark of it lands there.
      target = params[:period].to_s.match?(/\A\d{4}\z/) ? params[:period] : period
      if target != period || (params[:view] == 'beancount' && !params[:action])
        suffix = { 'beancount' => '/beancount/edit', 'review' => '/review' }[params[:view]]
        redirect "/accounts/#{Rack::Utils.escape_path(account)}/#{target}#{suffix}"
      end
      halt 404, 'Esta cuenta no usa reglas' if params[:view] == 'review' && !rules?(account)

      statement_page(account, period, view: params[:view]&.to_sym || :entries)
    end

    helpers do
      # The statement page. `review` is what a refused Revisar save shows again: the message,
      # the message of each row, and the values that the person typed.
      def statement_page(account, period, view:, review: {})
        paths = statement_paths(account, period)
        halt 404, 'No existe ese estado de cuenta' unless File.exist?(paths[:beancount])
        rows = statement_rows(account, paths)
        erb :statement, locals: {
          account: account, period: period, view: view, periods: Config.statement_periods(account),
          notice: statement_notice, **statement_text(paths[:beancount]), **rows,
          **review_locals(account, period, view, review, rows[:review_rows].to_a)
        }
      end

      # The text, its FIXME postings, its path in the ledger, and its digest, the version that a Revisar save expects.
      def statement_text(path)
        beancount = File.read(path)
        { beancount: beancount, fixme_count: beancount.scan(/^\s+Expenses:FIXME\b/).size,
          file: ledger_relative(path), digest: Digest::SHA256.hexdigest(beancount) }
      end

      def ledger_relative(path) = path.delete_prefix("#{File.expand_path(Config.ledger_dir)}/")
    end

    helpers do
      # Only the Default pipeline's transactions read as rows; an investment statement
      # (Fintual, Alpaca, CETES) shows the extraction summary and the Beancount text only.
      def statement_rows(account, paths)
        pipeline = Pipeline.for(Config.accounts[account])
        unless pipeline.runs_detailer?
          data = JSON.parse(File.read(paths[:json])) if File.exist?(paths[:json])
          return { rows: nil, review_rows: nil, totals: nil, summary: data && pipeline.summary(data) }
        end

        rows = StatementRows.read(paths[:beancount], Config.accounts[account])
        { rows: rows, review_rows: review_rows(rows), totals: StatementRows.totals(rows), summary: nil }
      end

      def statement_notice
        return "#{params[:detailed]} clasificadas, #{params[:remaining]} sin clasificar" if params[:detailed]
        return review_notice if params[:classified]
        return 'Guardado' if params[:saved]

        'Reglas guardadas. Aplica las reglas para usarlas.' if params[:rules]
      end
    end

    get '/accounts/:account/:yymm/pdf', PERIOD do
      halt 404, 'Cuenta desconocida' unless Config.accounts.key?(params[:account])

      redirect self.class.s3.presigned_url(Config.pdf_key(params[:account], params[:yymm])), 302
    end

    post '/accounts/:account/:yymm/detail', PERIOD do
      account, period = params.values_at(:account, :yymm)
      halt 404, 'Cuenta desconocida' unless Config.accounts.key?(account)
      beancount = statement_paths(account, period)[:beancount]
      halt 404, 'No existe ese estado de cuenta' unless File.exist?(beancount)
      halt 404, 'Esta cuenta no usa reglas' unless rules?(account)
      rules = Config.rules_path(account)
      halt 422, 'No hay reglas para esta cuenta' unless File.exist?(rules)

      stats = Ledger.lock do
        result = BeancountDetailer.new(beancount, rules).run
        commit("detail #{account} #{period}") if result[:detailed].positive?
        result
      end
      # Revisar while something is left, else Ver: an empty Revisar has nothing to do.
      view = '/review' if stats[:remaining].positive?
      redirect "/accounts/#{Rack::Utils.escape_path(account)}/#{period}#{view}" \
               "?detailed=#{stats[:detailed]}&remaining=#{stats[:remaining]}", 303
    end
  end
end
