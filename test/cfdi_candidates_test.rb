# frozen_string_literal: true

require 'test_helper'

# The transactions that a tax document can explain. The postings come from a fake of
# Reports.own_postings, and the files are real, because a candidate names its header.
class CfdiCandidatesTest < Minitest::Test
  include TestHelpers

  Candidates = Dineritos::CfdiCandidates
  FILE = 'main.beancount'
  ROW = { 'direction' => 'recibido', 'type' => 'I', 'issued_at' => '2025-03-10T09:58:12', 'paid_on' => nil,
          'total' => 1_044_000_000, 'currency' => 'MXN' }.freeze

  # Gives the postings of each transaction of the file that are in the days asked.
  class Postings
    attr_reader :asked

    def initialize(posts) = @posts = posts

    def own_postings(from, to, text: nil)
      @asked = [from, to, text]
      @posts.select { |post| post[:date].between?(from, to) }
    end
  end

  # Writes one transaction for each [date, amount] and returns the fake, with each posting
  # on the line of its amount.
  def ledger(dir, *transactions, currency: 'MXN')
    text = transactions.map do |date, amount|
      %(#{date} * "Tienda" "Compra"\n  Liabilities:TDC  #{amount} #{currency}\n  Expenses:Home\n\n)
    end
    File.write(File.join(dir, FILE), text.join)
    Postings.new(transactions.each_with_index.map do |(date, amount), index|
      { date: Date.iso8601(date), text: 'Tienda: Compra', file: FILE, line: (index * 4) + 2, account: 'Liabilities:TDC',
        amount: BigDecimal(amount), currency: currency }
    end)
  end

  def test_a_charge_of_the_same_amount_is_a_candidate_within_35_days
    with_ledger_dir do |dir|
      posts = ledger(dir, ['2025-02-03', '-1044.00'], ['2025-03-12', '-1044.00'], ['2025-04-20', '-1044.00'],
                     ['2025-03-10', '-900.00'], ['2025-03-10', '1044.00'])

      found = Candidates.of(ROW, [], reports: posts)

      assert_equal [['2025-03-12', 5, true], ['2025-02-03', 1, true]],
                   found.map { |post| [post[:date].iso8601, post[:line], post[:exact]] }, 'the nearest day first'
      assert_equal [Date.new(2025, 2, 3), Date.new(2025, 4, 14), nil], posts.asked
      assert_match(/\Amain\.beancount\|5\|\h{16}\z/, found.first[:pick])
    end
  end

  def test_a_charge_of_up_to_a_fifth_more_is_a_candidate_within_10_days
    with_ledger_dir do |dir|
      posts = ledger(dir, ['2025-03-11', '-1200.00'], ['2025-03-11', '-1252.81'], ['2025-03-25', '-1100.00'],
                     ['2025-03-09', '-1044.00'], ['2025-03-11', '-1000.00'])

      found = Candidates.of(ROW, [], reports: posts)

      assert_equal [[13, true], [1, false]], found.map { |post| [post[:line], post[:exact]] }, 'the same amount first'
    end
  end

  # Money comes in for a payroll receipt, on its pay date, and for an invoice that the person issued.
  def test_a_deposit_is_the_candidate_of_a_payroll_receipt_and_of_an_issued_invoice
    with_ledger_dir do |dir|
      posts = ledger(dir, ['2025-12-30', '1044.00'], ['2025-12-30', '-1044.00'])
      payroll = ROW.merge('type' => 'N', 'issued_at' => '2026-02-20T08:00:00', 'paid_on' => '2025-12-30')

      issued = ROW.merge('direction' => 'emitido', 'issued_at' => '2025-12-28T10:00:00')
      lines = ->(row) { Candidates.of(row, [], reports: posts).map { |post| post[:line] } }

      assert_equal [1], lines.call(payroll)
      assert_equal [1], lines.call(issued)
      assert_equal [5], lines.call(issued.merge('type' => 'E')), 'a credit note that the person issued is money out'
    end
  end

  def test_no_candidate_in_another_currency_or_for_a_document_without_a_total
    with_ledger_dir do |dir|
      posts = ledger(dir, ['2025-03-10', '-1044.00'], currency: 'USD')

      assert_empty Candidates.of(ROW, [], reports: posts)
      assert_empty Candidates.of(ROW.merge('total' => 0, 'currency' => 'XXX'), [], reports: posts)
    end
  end

  # A transaction that names the document is no candidate, and two postings of one
  # transaction are one candidate.
  def test_a_linked_transaction_is_no_candidate
    with_ledger_dir do |dir|
      posts = ledger(dir, ['2025-03-10', '-1044.00'], ['2025-03-11', '-1044.00'])
      twice = Postings.new(posts.own_postings(Date.new(2025, 1, 1), Date.new(2025, 12, 31)).flat_map do |post|
        [post, post.merge(line: post[:line] + 1)]
      end)

      found = Candidates.of(ROW, [{ file: FILE, line: 1 }], reports: twice)

      assert_equal([5], found.map { |post| post[:line] })
    end
  end

  # The search asks for half a year around the document, and takes every amount.
  def test_a_search_takes_every_amount
    with_ledger_dir do |dir|
      posts = ledger(dir, ['2025-06-01', '-10.00'], ['2025-03-01', '500.00'])

      found = Candidates.of(ROW, [], reports: posts, search: 'tienda')

      assert_equal([5, 1], found.map { |post| post[:line] })
      assert_equal [Date.new(2024, 9, 8), Date.new(2025, 9, 9), 'tienda'], posts.asked
    end
  end

  # The pick of a transaction changes with its text, and a line outside a file has none.
  def test_a_pick_names_the_header_and_changes_with_the_text
    with_ledger_dir do |dir|
      ledger(dir, ['2025-03-10', '-1044.00'])
      pick = Candidates.pick(FILE, 3)

      assert_match(/\Amain\.beancount\|1\|\h{16}\z/, pick)
      File.write(File.join(dir, FILE), File.read(File.join(dir, FILE)).sub('Compra', 'Otra'))

      refute_equal pick, Candidates.pick(FILE, 3)
      assert_nil Candidates.pick(FILE, 99)
      assert_nil Candidates.pick('../outside.beancount', 1)
    end
  end

  def doc(uuid, **fields)
    ROW.merge('uuid' => uuid, 'kind' => 'cfdi', 'status' => 'vigente').merge(fields.transform_keys(&:to_s))
  end

  # "Por ligar": a pair is one document and the one transaction with its amount within
  # three days, when neither has another.
  def test_a_pair_is_one_document_and_its_one_transaction
    with_ledger_dir do |dir|
      posts = ledger(dir, ['2025-03-12', '-1044.00'], ['2025-03-20', '-1044.00'], ['2025-04-02', '-50.00'],
                     ['2025-04-03', '-50.00'], ['2025-05-05', '-70.00'], ['2025-06-13', '9000.00'],
                     ['2025-07-01', '-80.00'])
      rows = [doc('a'), doc('b', issued_at: '2025-04-02T10:00:00', total: 50_000_000),
              doc('c', issued_at: '2025-05-04T10:00:00', total: 70_000_000),
              doc('d', issued_at: '2025-05-06T10:00:00', total: 70_000_000),
              doc('e', type: 'N', issued_at: '2025-06-20T10:00:00', paid_on: '2025-06-15', total: 9_000_000_000),
              doc('f', issued_at: '2025-07-01T10:00:00', total: 80_000_000, status: 'cancelado'),
              doc('g', issued_at: '2025-07-01T10:00:00', total: 80_000_000, direction: 'emitido')]

      pairs = Candidates.pairs(rows, {}, reports: posts)

      assert_equal [['a', 1, '2025-03-12'], ['e', 21, '2025-06-13']],
                   pairs.map { |row, transaction| [row['uuid'], transaction[:line], transaction[:date].iso8601] },
                   'not b (two charges), not c and d (one charge), not a cancelled or an issued document'
      assert_equal Candidates.pick(FILE, 1), pairs.first.last[:pick]
      assert_equal [Date.new(2025, 2, 28), Date.new(2025, 6, 25), nil], posts.asked
    end
  end

  def test_a_transaction_that_names_a_document_is_in_no_pair
    with_ledger_dir do |dir|
      posts = ledger(dir, ['2025-03-12', '-1044.00'])

      assert_empty Candidates.pairs([doc('a')], { 'z' => [{ file: FILE, line: 1 }] }, reports: posts)
      assert_empty Candidates.pairs([], {}, reports: nil)
    end
  end
end
