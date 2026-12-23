# frozen_string_literal: true

require 'digest'

module Dineritos
  # The transactions of the ledger that one tax document can explain, for the person to
  # tick on the page of the document. A candidate is a posting on an Assets or a Liabilities
  # account, in the currency of the document:
  #
  # - With the amount of the document, up to SAME_DAYS days from it.
  # - With up to a fifth more (a tip), up to NEAR_DAYS days from it.
  #
  # The day of a payroll receipt is its pay date. Money leaves for an invoice that the person
  # received, and comes in for a payroll receipt, a refund and an invoice that they issued.
  #
  # Measured on the real ledger in December 2026, with 497 received invoices: 225 have a
  # transaction of the same amount within 3 days, 49 more within 35, and 95 more have one
  # of up to a fifth more within 10. A smaller amount gave three candidates for each
  # document, so it is left to the search. Of 53 payroll receipts, 48 have their deposit.
  #
  # ponytail: one currency. An invoice in dollars that a card in pesos paid gets no
  # candidate, and the search finds it. Compare in pesos, at the rate of the document, if a
  # person has such invoices.
  module CfdiCandidates
    SAME_DAYS = 35
    NEAR_DAYS = 10
    NEAR = BigDecimal('1.2')
    SEARCH_DAYS = 183
    LIMIT = 50
    PAIR_DAYS = 3
    PAID_DAYS = 10

    module_function

    # Each { pick:, file:, line:, date:, text:, account:, amount:, currency:, exact: }: the
    # same amount first, then the nearest day. `links` (CfdiLinks) are the transactions
    # that name the document, which are no candidates. With `search`, the transactions of
    # half a year around the document with those words, whatever their amount.
    def of(row, links, reports: Reports, search: nil)
      day = day(row)
      posts = search ? searched(day, search, reports) : near(row, day, reports)
      ordered = posts.sort_by { |post| (post[:date] - day).abs }.partition { |post| post[:exact] }.flatten(1)
      transactions(ordered, links).first(LIMIT)
    end

    # The pairs that "Por ligar" offers, each [row, transaction]: a document of `rows` and
    # the one transaction with its amount up to PAIR_DAYS days from it, when that transaction
    # has no other document of `rows` and names no document yet. `links` is CfdiLinks.all.
    # A payment receipt has PAID_DAYS days from the day of its payment: the receipt says when
    # the issuer got the money, and a card charge is in the ledger some days before.
    # Measured on the real ledger in December 2026: 262 pairs, in about 100 ms for a year.
    # ponytail: a document of another tax year is no rival (a January charge that an invoice
    # of December 31 also fits). The person clears the box of a wrong pair.
    def pairs(rows, links, reports: Reports)
      rows = rows.select { |row| pairable?(row) }
      posts = pair_postings(rows, reports)
      taken = links.values.flatten
      alone(rows.to_h { |row| [row, pair_transactions(row, posts, taken)] })
    end

    # The postings of the days of `rows`, by amount: one query for all.
    def pair_postings(rows, reports)
      first, last = rows.map { |row| day(row) }.minmax
      return {} unless first

      reports.own_postings(first - PAID_DAYS, last + PAID_DAYS).group_by { |post| amount_key(post) }
    end

    # Of { row => transactions }, each row with one transaction that no other row has.
    def alone(found)
      rivals = found.values.flatten.map { |transaction| transaction[:pick] }.tally
      found.select { |_, list| list.one? && rivals[list.first[:pick]] == 1 }.map { |row, list| [row, list.first] }
    end

    # A valid payroll receipt, or an invoice or a payment receipt that the person received.
    # The caller leaves out an invoice that has a payment receipt: the receipt stands for it.
    def pairable?(row)
      row['kind'] == 'cfdi' && row['status'] == 'vigente' && row['total'].positive? &&
        (row['type'] == 'N' || (%w[I P].include?(row['type']) && row['direction'] == 'recibido'))
    end

    def pair_transactions(row, posts, taken)
      days = row['type'] == 'P' ? PAID_DAYS : PAIR_DAYS
      near = posts.fetch(amount_key(amount: signed_total(row), currency: row['currency']), [])
                  .select { |post| (post[:date] - day(row)).abs <= days }
      transactions(near, taken)
    end

    # 1044 and 1044.00 are one amount.
    def amount_key(post) = [post[:amount].to_s, post[:currency]]

    # The day that the money moved: the pay date of a payroll receipt and of a payment
    # receipt, else the date.
    def day(row) = Date.iso8601((row['paid_on'] || row['issued_at'])[0, 10])

    def searched(day, words, reports) = reports.own_postings(day - SEARCH_DAYS, day + SEARCH_DAYS, text: words)

    def near(row, day, reports)
      total = signed_total(row)
      return [] if total.zero?

      reports.own_postings(day - SAME_DAYS, day + SAME_DAYS)
             .select { |post| fits?(post, row['currency'], total, day) }
             .map { |post| post.merge(exact: post[:amount] == total) }
    end

    # The total with the sign of the posting that the document explains.
    def signed_total(row) = BigDecimal(row['total']) / 1_000_000 * (inflow?(row) ? 1 : -1)

    # The amount of the document on any of the days, or up to a fifth more near its day.
    def fits?(post, currency, total, day)
      ratio = post[:amount] / total
      post[:currency] == currency && (ratio == 1 || (ratio.between?(1, NEAR) && (post[:date] - day).abs <= NEAR_DAYS))
    end

    # Each posting as its transaction, once, without the ones of `links`.
    def transactions(posts, links)
      taken = links.map { |link| link.values_at(:file, :line) }
      posts.filter_map { |post| transaction(post) }.uniq { |post| post[:pick] }
           .reject { |post| taken.include?(post.values_at(:file, :line)) }
    end

    def inflow?(row) = (row['direction'] == 'emitido') ^ %w[E N].include?(row['type'])

    # The posting as its transaction: the line of its header, and its pick.
    def transaction(post)
      block = LedgerEdit.new(file: post[:file], line: post[:line]).block
      post.merge(line: block[:first], pick: [post[:file], block[:first], digest(block[:text])].join('|'))
    rescue LedgerEdit::NotFound
      nil
    end

    # What a form sends back for one transaction: its file, the line of its header, and a
    # digest of its text, so that a save can tell that the file changed under the page.
    def pick(file, line) = transaction(file: file, line: line)&.fetch(:pick)

    def digest(text) = Digest::SHA256.hexdigest(text)[0, 16]
  end
end
