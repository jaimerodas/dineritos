# frozen_string_literal: true

module Dineritos
  # The link between a transaction of the ledger and its tax documents. The transaction
  # says it, in one line of metadata: `cfdi: "<uuid>"`, with the UUID in lower case. A
  # transaction that several documents explain has their UUIDs in that one line, with a
  # space between them: one deposit can pay two payroll receipts.
  #
  # The ledger is the only place that keeps the link. So a link that a person types by
  # hand counts the same as one that Revisar writes, and a pull or a hand edit cannot
  # leave a second store behind. The way back, from a document to its transactions, is a
  # scan of the ledger's files: two transactions can name one document, as two payments do.
  module CfdiLinks
    KEY = 'cfdi'
    HEADER = /\A(\d{4}-\d\d-\d\d)\s+(?:[*!]|txn)/
    LINK = /\A\s+#{KEY}:\s*"([^"]*)"/
    UUID = /\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/

    # { uuid => [{ file:, line:, date:, text: }] }: the transactions that name each document,
    # the earliest first. `file` is as /files/ takes it, `line` is the header, and `text` is
    # its payee and narration. A ledger that LedgerFiles refuses has no links.
    def self.all
      pairs = LedgerFiles.all.flat_map { |path| scan(path) }
      pairs.sort_by { |_, link| link.values_at(:date, :file, :line) }
           .group_by(&:first).transform_values { |group| group.map(&:last) }
    rescue LedgerFiles::Unsafe
      {}
    end

    # The UUIDs of the value of a `cfdi:` line, in lower case and once each.
    def self.uuids(value) = value.to_s.downcase.scan(UUID).uniq

    # The text of one transaction with `uuid` in its `cfdi:` line: after the ones that the
    # line has, or in a new line under the header.
    def self.add(text, uuid) = rewrite(text) { |uuids| uuids | [uuid] }

    # The text of one transaction without `uuid`. A line with no UUID left goes away.
    def self.remove(text, uuid) = rewrite(text) { |uuids| uuids - [uuid] }

    # The text of one transaction with the second UUID of `pair` in place of the first: an
    # invoice gives its link to its payment receipt.
    def self.swap(text, pair) = rewrite(text) { |uuids| (uuids - [pair.first]) | [pair.last] }

    def self.rewrite(text)
      lines = text.lines
      at = lines.index { |line| line.match?(LINK) }
      uuids = yield(at ? uuids(lines[at][LINK, 1]) : [])
      lines.delete_at(at) if at
      lines.insert(at || 1, written(lines, uuids)) unless uuids.empty?
      lines.join
    end

    # The line, with the indent and the line end of the transaction.
    def self.written(lines, uuids)
      %(#{lines[1].to_s[/\A[ \t]+/] || '  '}#{KEY}: "#{uuids.join(' ')}"#{lines.first[/\r?\n\z/] || "\n"})
    end

    # [[uuid, link]] of one file.
    def self.scan(path)
      text = File.read(path)
      return [] unless text.include?("#{KEY}:")

      header = nil
      text.each_line.with_index(1).flat_map do |line, number|
        header = link(path, line, number) if line.match?(HEADER)
        header ? uuids(line[LINK, 1]).map { |uuid| [uuid, header] } : []
      end
    end

    def self.link(path, line, number)
      header = Beancount::Header.parse(line)
      { file: Reports.ledger_file(path), line: number, date: line[HEADER, 1],
        text: [header&.payee, header&.narration].compact.join(': ') }
    end
    private_class_method :scan, :link
  end
end
