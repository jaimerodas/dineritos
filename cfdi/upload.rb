# frozen_string_literal: true

require_relative 'dineritos'
require_relative 'packages'
require_relative 'board'

module CfdiCli
  # Sends the XML of zips and folders to Dineritos, one by one. Its row of the board has a
  # bar while it goes and the counts at the end. Then `summary` lists the new documents.
  class Upload
    TYPES = { 'I' => 'factura', 'E' => 'nota de crédito', 'P' => 'pago', 'N' => 'nómina', 'T' => 'traslado' }.freeze
    LISTED = 30
    NAME = 34

    Totals = Struct.new(:new, :known, :rejected)

    def initialize(dineritos:, board:)
      @dineritos = dineritos
      @board = board
      @ui = board.screen
      @totals = Totals.new([], 0, [])
    end

    attr_reader :totals

    # Sends every XML of `sources`. Dineritos::Error when Dineritos stops answering: what
    # went before it is in `totals`, and the same sources can go again.
    def send_all(sources)
      @row = @board.row('Subida', 'abriendo los zips…')
      @row.extra = -> { [[@pace, counts].compact.join(' · '), @last].compact }
      Packages.open(sources) { |files| files.each_with_index { |file, index| send_one(file, index, files.size) } }
      @board.finish(@row, :ok, counts)
    rescue StandardError
      @board.finish(@row, :no, counts)
      raise
    end

    def summary
      listing
      totals.rejected.each { |name, reason| @ui.report(:no, 'Rechazada', "#{name}: #{reason}") }
    end

    private

    def send_one(file, index, total)
      @row.plain = "#{total} #{total == 1 ? 'documento' : 'documentos'}"
      @row.text = "#{@ui.bar(index, total)}  #{100 * index / total}% · #{index} de #{total}"
      @pace = pace(index, total)
      @board.refresh
      count(file, @dineritos.upload(File.binread(file)))
    end

    # 2.4/s · faltan 1:02, from the second second on.
    def pace(done, total)
      seconds = @board.now.call - @row.started
      return unless done.positive? && seconds >= 1

      "#{(done / seconds).round(1)}/s · faltan #{Ui.clock((total - done) * seconds / done)}"
    end

    def count(file, sent)
      case sent.result
      when :new then totals.new << sent.detail
      when :known then totals.known += 1
      else totals.rejected << [File.basename(file), sent.detail['error']]
      end
      @last = latest(sent.detail)
    end

    # The document that just went, under the bar.
    def latest(document)
      return unless document['nombre']

      @ui.paint("→ #{name(document['nombre'])} · #{type(document)} #{amount(document)}".strip, :dim)
    end

    def counts
      [[totals.new.size, %w[nueva nuevas], :green], [totals.known, ['que ya estaba', 'que ya estaban'], :dim],
       [totals.rejected.size, %w[rechazada rechazadas], :red]]
        .reject { |count, _, style| count.zero? && style == :red }.map { |part| counted(*part) }.join(' · ')
    end

    def counted(count, words, style) = @ui.paint("#{count} #{words[count == 1 ? 0 : 1]}", count.zero? ? :dim : style)

    # The new documents, the latest first.
    def listing
      rows = newest
      rows.first(LISTED).each { |document| @ui.say("  #{row(document)}") }
      @ui.note("y #{rows.size - LISTED} más") if rows.size > LISTED
    end

    def newest = totals.new.sort_by { |document| document['fecha'].to_s }.reverse

    def row(document)
      [@ui.paint(document['fecha'], :dim), document['direccion'] == 'emitido' ? 'emitida ' : 'recibida',
       name(document['nombre'].to_s).ljust(NAME), type(document).ljust(15),
       amount(document).rjust(14)].join('  ')
    end

    # A payment receipt has the currency XXX and no amount.
    def amount(document) = document['moneda'] == 'XXX' ? '' : Ui.money(document['total'], document['moneda'])
    def name(text) = text.size > NAME ? "#{text[0, NAME - 1]}…" : text

    def type(document)
      document['clase'] == 'retencion' ? 'retención' : TYPES.fetch(document['tipo'], document['tipo'])
    end
  end
end
