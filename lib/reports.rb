# frozen_string_literal: true

require 'bigdecimal'
require 'date'
require 'json'
require 'open3'

module Dineritos
  # Whole-ledger reports through rustledger: one BQL query per page, JSON back.
  # The binary only reads the ledger. Dates arrive as Date objects, so nothing
  # from the request reaches the query string unparsed.
  module Reports
    class Error < StandardError; end

    EARNINGS = 'Equity:Utilidades-acumuladas'
    UNREALIZED = 'Equity:Ganancias-no-realizadas'
    CONVERSIONS = 'Equity:Conversiones'
    # Rows the balance sheet makes up. They are not accounts, so no journal.
    SYNTHETIC = [EARNINGS, UNREALIZED, CONVERSIONS].freeze
    # rledger 0.25's messages of a posting to an account that was never opened (E1001), and to one
    # that closed before it (E1003).
    NEVER_OPENED = /\AAccount (\S+) was never opened/
    INACTIVE = /\APosting to inactive account (\S+) on \S+ \(closed on (\S+)\)/

    module_function

    # Income and Expenses postings in [from, to]: {account => {currency => BigDecimal}}.
    # With `mxn`, every posting is restated at the closing rate of the period. `roots` can add Equity.
    def income(from, to, mxn: true, roots: 'Income|Expenses')
      total = mxn ? valued(to, true) : 'SUM(position)'
      query("SELECT account, #{total} AS total WHERE date >= #{from.iso8601} AND date <= #{to.iso8601} " \
            "AND account ~ '^(#{roots})' GROUP BY account")
    end

    # Assets, Liabilities and Equity at market value on `at`, in the ledger's own
    # signs (a credit is negative; the view flips Equity). Three made-up equity rows
    # make Assets - Liabilities = Equity hold: Income and Expenses up to that day as
    # retained earnings, cost over market of the assets as unrealized gains, and
    # whatever is left as conversions, which is old cross-currency postings restated
    # at the rate of `at`. Two queries: market value, and cost of the assets.
    def balance(at, mxn: true)
      rows = query("SELECT account, #{valued(at, mxn)} AS total WHERE date <= #{at.iso8601} GROUP BY account")
      at_cost = query("SELECT account, #{valued(at, mxn, cost: true)} AS total WHERE date <= #{at.iso8601} " \
                      "AND account ~ '^Assets' GROUP BY account")
      sheet, earned = rows.partition { |account, _| account.start_with?('Assets', 'Liabilities', 'Equity') }
      sheet.to_h.merge(synthetic_rows(sheet.to_h, earned.to_h, at_cost))
    end

    # What each asset and each debt was worth in MXN on `at`: the figures of the balance sheet
    # without its equity, so one query.
    def worth(at)
      query("SELECT account, #{valued(at, true)} AS total WHERE date <= #{at.iso8601} " \
            "AND account ~ '^(Assets|Liabilities)' GROUP BY account")
    end

    # The net worth in MXN on each of `dates`: month ends, and a last one on any day. One query, with a
    # column for each date, the postings of each month at the price of that date. A date adds up the
    # months until its own.
    def worth_over(dates)
      months = table(worth_over_query(dates)).map { |year, month, *sums| [Date.new(year, month), sums] }
      dates.each_with_index.map do |date, i|
        until_date = months.filter_map { |month, sums| inventory(sums[i]) if month <= date }
        total(until_date)['MXN'] || BigDecimal('0')
      end
    end

    def worth_over_query(dates)
      columns = dates.each_with_index.map { |date, i| "#{valued(date, true)} AS d#{i}" }
      "SELECT year, month, #{columns.join(', ')} WHERE date <= #{dates.last.iso8601} " \
        "AND account ~ '^(Assets|Liabilities)' GROUP BY year, month"
    end

    def synthetic_rows(sheet, earned, at_cost)
      assets = sheet.select { |account, _| account.start_with?('Assets') }.values
      rows = { EARNINGS => total(earned.values), UNREALIZED => total(at_cost.values + negated(assets)) }
      rows.merge(CONVERSIONS => total(negated(sheet.values + rows.values)))
    end

    def negated(amounts_list) = amounts_list.map { |amounts| amounts.transform_values(&:-@) }

    # {currency => sum} over a list of {currency => number}, without the zeros.
    def total(amounts_list)
      sum = Hash.new(BigDecimal('0'))
      amounts_list.each { |amounts| amounts.each { |c, n| sum[c] += n } }
      sum.reject { |_, n| n.zero? }
    end

    # One entry per transaction with a posting under `prefix` ('' keeps every
    # transaction, every posting unmatched), each with all of its postings,
    # matched ones first.
    # `ids` limits it to those transactions, the journal's page, which the
    # index already filtered by text; [] runs no query.
    def journal(prefix, from, to, mxn: true, ids: nil)
      return [] if ids == []

      bql = journal_query(from, to, mxn: mxn)
      bql += " AND id IN (#{ids.join(', ')})" if ids
      rows = table(bql).map { |row| journal_row(row) }
      rows.group_by { |row| row[:id] }.values.filter_map { |postings| journal_transaction(prefix, postings) }
    end

    # Every transaction of the journal, light: its id, date, payee and only the
    # postings under `prefix`, all matched. The page counts, totals, sorts and
    # charts these, then fetches its own transactions whole through `journal`.
    # With '' there are no postings and no payee.
    def journal_index(prefix, from, to, mxn: true, text: nil)
      table(journal_index_query(prefix, from, to, mxn, text)).group_by(&:first).map do |id, postings|
        _, date, payee = postings.first
        { id: id, date: Date.iso8601(date), payee: payee,
          postings: postings.filter_map { |p| { account: p[3], amount: amount(p[4]), matched: true } if p[3] } }
      end
    end

    # `prefix` is validated by the route before it gets here, as in `opening`.
    def journal_index_query(prefix, from, to, mxn, text)
      where = journal_where(from, to, text)
      return "SELECT id, date WHERE #{where} GROUP BY id, date" if prefix.empty?

      "SELECT id, date, payee, account, #{journal_amount(to, mxn)} AS amount WHERE #{where} " \
        "AND account ~ '^#{prefix}(:|$)'"
    end

    # The rows of a query as arrays in column order, from either shape.
    def table(bql) = JSON.parse(run(bql)).fetch('rows').map { |row| row.is_a?(Hash) ? row.values : row }

    # The balance of `prefix` (the account and its subtree) the day before `from`,
    # {currency => BigDecimal} in the ledger's sign; with `mxn`, at the closing
    # rate of `to`, like the journal's postings, so opening plus postings lands on
    # the balance sheet's figure. `prefix` is validated by the route before it gets here.
    def opening(prefix, from, to, mxn: true)
      sum = mxn ? valued(to, true) : 'SUM(position)'
      rows = query("SELECT account, #{sum} AS total WHERE date < #{from.iso8601} " \
                   "AND account ~ '^#{prefix}(:|$)' GROUP BY account")
      total(rows.values)
    end

    # No account clause: a transaction's other postings are needed too, so the
    # prefix filter runs in Ruby once the rows are grouped.
    def journal_query(from, to, mxn:)
      "SELECT id, date, flag, payee, narration, filename, lineno, account, #{journal_amount(to, mxn)} AS amount, " \
        "ENTRY_META('source_desc') AS original, ENTRY_META('cfdi') AS cfdi WHERE #{journal_where(from, to, nil)}"
    end

    # The postings on the person's own accounts in [from, to], for the candidates of a tax
    # document (CfdiCandidates), each with its file and its line. `text` filters on payee or
    # narration, escaped as the journal's `q`. A posting of a commodity has its units.
    def own_postings(from, to, text: nil)
      rows = table('SELECT date, payee, narration, filename, lineno, account, position ' \
                   "WHERE #{journal_where(from, to, text)} AND account ~ '^(Assets|Liabilities):'")
      rows.filter_map do |date, payee, narration, *place, position|
        units = position&.fetch('units', nil) or next
        { date: Date.iso8601(date), text: [payee, narration].compact.join(': '), file: ledger_file(place[0]),
          line: place[1], account: place[2], amount: BigDecimal(units['number']), currency: units['currency'] }
      end
    end

    def journal_amount(to, mxn) = mxn ? "CONVERT(position, 'MXN', #{to.iso8601})" : 'position'

    def journal_where(from, to, text)
      where = "date >= #{from.iso8601} AND date <= #{to.iso8601}"
      where += " AND (payee ~ '#{bql_text(text)}' OR narration ~ '#{bql_text(text)}')" if text && !text.strip.empty?
      where
    end

    # A journal row in column order (`table` flattens either shape).
    # `lineno` is the posting's line; LedgerEdit walks back from it to the header.
    # `original` is the bank's description, which a rule or an edit that replaces the narration keeps.
    # `cfdi` is the line that names the tax documents of the transaction (CfdiLinks).
    def journal_row(row)
      id, date, flag, payee, narration, file, line, account, amount_value, original, cfdi = row
      { id: id, date: Date.iso8601(date), flag: flag, payee: payee, narration: narration, original: original,
        cfdi: cfdi, file: ledger_file(file), line: line, account: account, amount: amount(amount_value) }
    end

    # {currency => BigDecimal} from a position ({units: ...}), a CONVERT amount, or an entry of an
    # inventory: bare in rledger 0.24, {cost:, units:} since 0.25.
    def amount(value)
      units = value['units'] || value
      { units['currency'] => BigDecimal(units['number']) }
    end

    # One transaction from its grouped rows, or nil when none of its postings
    # match `prefix`. Matched postings sort before unmatched ones: the account of the page, then where it went.
    def journal_transaction(prefix, rows)
      postings = rows.map do |r|
        { account: r[:account], amount: r[:amount], matched: journal_matches?(prefix, r[:account]) }
      end
      return nil unless prefix.empty? || postings.any? { |p| p[:matched] }

      matched, unmatched = postings.partition { |p| p[:matched] }
      rows.first.slice(:id, :date, :flag, :payee, :narration, :original, :cfdi, :file, :line)
          .merge(postings: matched + unmatched)
    end

    # The account itself or anything under it. '' matches nothing: Expenses:Foo never covers Expenses:Food.
    def journal_matches?(prefix, account)
      account == prefix || account.start_with?("#{prefix}:")
    end

    # A raw string into a BQL regex literal: escaped, then `'` becomes `.` (a
    # wildcard), because a BQL string cannot contain an escaped quote.
    def bql_text(text)
      Regexp.escape(text).gsub("'", '.')
    end

    # The balance assertions in [from, to], filtered to `prefix` and its subtree, like the
    # journal (`prefix` is validated by the route before it gets here). `#balances` has the
    # amount but no location; `#entries` has the location but no account for a balance, so
    # this zips the two queries, which come back in the same order (measured: 479 rows each,
    # dates equal pairwise). A pair whose dates differ drops the location only, so the row
    # shows with no edit button.
    # ponytail: assumes the two queries stay in lockstep; rustledger gives no shared id to join on.
    def balances(prefix, from, to)
      amounts = table("SELECT date, account, amount FROM #balances WHERE date >= #{from.iso8601} " \
                      "AND date <= #{to.iso8601}")
      locations = table("SELECT date, filename, lineno FROM #entries WHERE type = 'balance' " \
                        "AND date >= #{from.iso8601} AND date <= #{to.iso8601}")
      amounts.zip(locations).filter_map { |row, location| balance_row(prefix, row, location) }
    end

    def balance_row(prefix, row, location)
      date, account, amount_value = row
      return nil unless journal_matches?(prefix, account)

      loc_date, file, line = location
      located = loc_date == date
      { date: Date.iso8601(date), account: account, amount: amount(amount_value),
        file: located ? ledger_file(file) : nil, line: located ? line : nil }
    end

    # The earliest transaction, for the `all` period and the period menu.
    # A ledger with no transactions yet answers nil, and the pages say so.
    def first_date
      value = table('SELECT MIN(date) AS first').dig(0, 0)
      Date.iso8601(value) unless value.to_s.empty?
    end

    # BQL for a group's total: market value in MXN at the latest price on or before
    # `at`, stocks via USD, with a commodity that has no price left as it is, so it
    # shows in its own column; or, without `mxn`, valued in its own currency. With
    # `cost`, the book value instead of the market value.
    def valued(at, mxn, cost: false)
      expr = cost ? 'COST(position)' : 'position'
      return "SUM(CONVERT(#{expr}, 'MXN', #{at.iso8601}))" if mxn

      cost ? 'SUM(COST(position))' : "VALUE(SUM(position), #{at.iso8601})"
    end

    # {account => {currency => BigDecimal}}. Without a conversion, a commodity has one entry per lot.
    def query(bql)
      table(bql).to_h { |account, sum| [account, inventory(sum)] }
    end

    # {currency => BigDecimal} of a SUM.
    def inventory(sum) = total(sum['positions'].map { |position| amount(position) })

    # The `--` keeps a query that starts with `-` from being an option: `-o<path>` would
    # write a file, and `-F<path>` would read one.
    def run(bql, format: 'json')
      out, err, code = safe_capture('query', '--no-cache', '-q', '-f', format, '--', Config.main_file, bql)
      return out if code.zero?

      raise Error, err.strip.empty? ? "rledger salió con #{code}" : err.strip
    rescue LedgerFiles::Unsafe => e
      raise Error, e.message
    end

    # `rledger check` over the whole ledger: [] when it is clean, else one
    # {code:, message:, file:, line:, end_line:} per error, the file relative to the
    # ledger. `line` is the directive's first line and `end_line` the first line past
    # it (blank lines after it included). Warnings are left out, and a parse error
    # that rledger reports twice is listed once. Without `--no-cache` the binary
    # would leave a cache file in the clone.
    # A ledger that LedgerFiles refuses is one UNSAFE error at the line to fix, and rledger
    # does not run. So the badge and the editors show it, and an edit can repair it.
    def check
      out, err, code = safe_capture('check', '--no-cache', '-f', 'json', Config.main_file)
      JSON.parse(out).fetch('diagnostics').select { |d| d['severity'] == 'error' }.map { |d| check_error(d) }.uniq
    rescue LedgerFiles::Unsafe => e
      [unsafe_error(e)]
    rescue JSON::ParserError, KeyError
      raise Error, err.strip.empty? ? "rledger salió con #{code}" : err.strip
    end

    def unsafe_error(unsafe)
      { code: 'UNSAFE', message: unsafe.problem, file: unsafe.file, line: unsafe.line, end_line: unsafe.line + 1 }
    end

    # An E1001 also names its `account`, so the edit dialog can offer to open it.
    def check_error(diagnostic)
      code, message, file, line, end_line = diagnostic.values_at('code', 'message', 'file', 'line', 'end_line')
      { code: code, message: in_spanish(message), file: ledger_file(file), line: line, end_line: end_line,
        account: message[NEVER_OPENED, 1] }.compact
    end

    # The two errors that an account field can cause (E1001 and E1003), in the words of Revisar.
    def in_spanish(message)
      case message
      when NEVER_OPENED then LedgerAccounts.missing(Regexp.last_match(1))
      when INACTIVE then LedgerAccounts.closed_on(Regexp.last_match(1), Regexp.last_match(2))
      else message
      end
    end

    # A file rledger printed, relative to the ledger. rledger resolves symlinks, and
    # bin/dev reaches the ledger through one, so the root is the real path too.
    def ledger_file(file)
      file.delete_prefix("#{File.realpath(Config.ledger_dir)}/")
    end

    # `capture`, only on a ledger that LedgerFiles passed. The lock keeps a pull or a
    # write from landing between the walk and the rledger run.
    def safe_capture(*)
      Ledger.lock do
        LedgerFiles.all
        capture(*)
      end
    end

    # [stdout, stderr, exit status] of one rledger call. The one seam the tests stub.
    # rledger gets PATH, HOME and TZ, and nothing else of Puma's environment, which holds the secrets.
    def capture(*)
      out, err, status = Open3.capture3(ENV.slice('PATH', 'HOME', 'TZ'), Config.rledger, *, unsetenv_others: true)
      [out, err, status.exitstatus]
    rescue Errno::ENOENT
      raise Error, "rustledger no está instalado (#{Config.rledger}): brew install rustledger, o pon RLEDGER"
    end

    # One row per account and per ancestor, in tree order, with the parents
    # carrying the sum of their subtree: {name:, depth:, amounts:, total:}.
    # An account at zero in every currency is left out, as on a printed sheet.
    # `sort` orders the siblings under each parent: `name-asc`, `name-desc`, or `<currency>-asc|desc`,
    # by the subtotal in that currency in the report sign, so desc is the biggest first on every root.
    def tree(flat, sort: 'name-asc')
      sums = subtotals(flat.reject { |_, amounts| amounts.values.all?(&:zero?) })
      branch(sums, nil, order(sums, sort))
    end

    # The sort of a sibling group. An amount tie keeps the names ascending in either direction.
    def order(sums, sort)
      by, _, direction = sort.rpartition('-')
      flip = direction == 'desc' ? -1 : 1
      lambda do |names|
        next names.sort_by { |k| [sums[k][by] * sign(k) * flip, k] } unless by == 'name'

        flip.negative? ? names.sort.reverse : names.sort
      end
    end

    # The rows under `parent`, each followed by its own subtree.
    # ponytail: O(n²) children scan; ~130 accounts.
    def branch(sums, parent, children)
      depth = parent ? parent.count(':') + 1 : 0
      names = sums.keys.select { |k| k.count(':') == depth && (parent.nil? || k.start_with?("#{parent}:")) }
      children.call(names).flat_map do |name|
        rows = branch(sums, name, children)
        [{ name: name, depth: depth, amounts: sums[name], total: !rows.empty? }, *rows]
      end
    end

    # The report sign: a credit account reads positive on the page.
    def sign(account) = account.start_with?('Income', 'Liabilities', 'Equity') ? -1 : 1

    # The sign of a journal row: positive when the person's net worth goes up. Assets and
    # Liabilities already read so in the ledger. So a charge is negative on its card and
    # on its expense account, and income is positive.
    def money_sign(account) = account.start_with?('Assets', 'Liabilities') ? 1 : -1

    def subtotals(flat)
      sums = Hash.new { |h, k| h[k] = Hash.new(BigDecimal('0')) }
      flat.each do |account, amounts|
        parts = account.split(':')
        parts.each_index { |i| amounts.each { |cur, n| sums[parts[..i].join(':')][cur] += n } }
      end
      sums
    end
  end
end
