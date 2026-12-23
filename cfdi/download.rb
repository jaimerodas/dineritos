# frozen_string_literal: true

require 'date'
require_relative 'sat'
require_relative 'board'

module CfdiCli
  # The part of a run that talks to the SAT: it presents a request for each kind of
  # document, asks how each one goes until none waits, and saves the zips.
  #
  # A request is presented once, here at the start, and never again in the run: the SAT
  # gives the XML of the same days twice, ever. So a failure after that only waits and
  # asks again; it presents nothing. A request that still waits when the person stops the
  # run is in Requests, and the next run goes on with it.
  class Download
    KINDS = %w[recibidos emitidos retenciones].freeze
    MARGIN = 3 # days before the latest document: an invoice can get its stamp 72 hours late
    WAITS = [15, 30, 60, 60, 60, 120].freeze # seconds to each check of a request, and then LATER
    LATER = 300
    REFUSALS = { '5002' => 'el SAT ya entregó esos días dos veces, y no los entrega más',
                 '5005' => 'el SAT ya prepara una solicitud igual: corre esto más tarde' }.freeze
    GONE = %i[failed rejected expired].freeze

    # `every` is the seconds from the last check to the next one, at `due`. `line` is the
    # row of the board.
    Row = Struct.new(:kind, :from, :to, :request, :mark, :text, :checks, :due, :every, :line) do
      def waiting? = mark.nil?
    end

    # The clock is the one of the board. `pause` waits: the tests give their own.
    def initialize(sat:, requests:, board:, pause: Kernel.method(:sleep))
      @sat = sat
      @requests = requests
      @display = Display.new(board)
      @now = board.now
      @pause = pause
    end

    # `latest` is the day of the ledger's latest document of each kind (Dineritos#latest).
    # Gives the rows, each with how it ended. One that ended :ok has zips in Requests#pending.
    def run(latest)
      @rows = KINDS.map { |kind| row(kind, latest[kind]) }
      @rows.each do |row|
        start(row)
        draw
      end
      wait while @rows.any?(&:waiting?)
      @rows
    end

    private

    def draw = @display.draw(@rows)

    def row(kind, latest)
      Row.new(kind, *period(latest), nil, nil, 'pidiendo al SAT…', 0, @now.call).tap do |row|
        row.line = @display.add(row)
      end
    end

    # From three days before the latest document, or six years back, which is as far as
    # the SAT goes; to yesterday, because today is not over.
    def period(latest)
      today = @now.call.to_date
      [latest ? Date.iso8601(latest) - MARGIN : today.prev_year(6) + 1, today - 1]
    end

    def start(row)
      row.request = @requests.waiting(row.kind)
      return resume(row) if row.request
      return finish(row, :skip, 'ya pediste esos días: nada nuevo') if @requests.answered(row.kind, row.from, row.to)

      present(row)
    end

    # A request of an earlier run: its days, not the ones of today.
    def resume(row)
      row.from, row.to = row.request.values_at('from', 'to')
      row.text = nil
    end

    def present(row)
      days = [row.from, row.to]
      presented = @sat.present(row.kind, *days)
      return finish(row, :no, refusal(presented)) unless presented.id

      row.request = @requests.add(row.kind, *days, presented.id, @now.call)
      schedule(row)
    rescue Sat::Error => e
      finish(row, :no, e.message)
    end

    def refusal(presented)
      REFUSALS.fetch(presented.code) { "el SAT no la aceptó: #{presented.message} (#{presented.code})" }
    end

    def gone(status) = "el SAT la rechazó: #{status.message} (#{status.code})"

    def wait
      @rows.select { |row| row.waiting? && row.due <= @now.call }.each { |row| check(row) }
      draw
      @pause.call(1) if @rows.any?(&:waiting?)
    end

    # An answer that says neither "finished" nor "gone" keeps the request waiting: a
    # request marked as failed by mistake would be presented again.
    def check(row)
      status = @sat.status(row.kind, row.request['id'])
      if status.state == :done then collect(row, status)
      elsif status.code == '5004' then close(row, 'empty', :skip, 'sin documentos en esos días')
      elsif GONE.include?(status.state) then close(row, 'failed', :no, gone(status))
      else schedule(row)
      end
    rescue Sat::Error => e
      schedule(row, e.message)
    end

    # The SAT gives a package twice too, so a zip that is on disk is not asked for again.
    def collect(row, status)
      status.packages.reject { |package| File.exist?(@requests.zip(package)) }.each { |package| fetch(row, package) }
      row.request.merge!('packages' => status.packages, 'documents' => status.documents)
      close(row, 'done', :ok, "#{status.documents} #{status.documents == 1 ? 'documento' : 'documentos'}")
    end

    def fetch(row, package)
      row.text = "bajando #{package}"
      draw
      @requests.keep(package, @sat.download(row.kind, package))
    end

    def close(row, state, mark, text)
      row.request['state'] = state
      @requests.save
      finish(row, mark, text)
    end

    def finish(row, mark, text)
      row.mark = mark
      row.text = text
    end

    def schedule(row, trouble = nil)
      row.every = WAITS[row.checks] || LATER
      row.due = @now.call + row.every
      row.checks += 1
      row.text = trouble
    end

    # What the rows say on the board.
    class Display
      NAMES = { 'recibidos' => 'Recibidas', 'emitidos' => 'Emitidas', 'retenciones' => 'Retenciones' }.freeze

      def initialize(board)
        @board = board
        @now = board.now
      end

      def add(row) = @board.row(NAMES.fetch(row.kind), said(row))

      def draw(rows)
        rows.each do |row|
          state(row, row.line)
          timing(row, row.line)
        end
        @board.refresh
      end

      private

      def state(row, line)
        line.text = said(row)
        line.mark = row.mark
        line.ended ||= @now.call if row.mark
      end

      # The clock of a row counts from when the SAT took its request, also in a later run.
      def timing(row, line)
        line.started = Time.iso8601(row.request['at']) if row.request
        line.extra = (-> { countdown(row) } if row.every)
      end

      def said(row)
        days = @board.screen.paint("#{Ui.day(row.from)} → #{Ui.day(row.to)}", :dim)
        "#{days}  #{row.text || 'el SAT la prepara'}"
      end

      # Under a waiting row: how much of the wait to the next check is gone, and which
      # check it is.
      def countdown(row)
        left = (row.due - @now.call).clamp(0, row.every)
        gone = (10 * (1 - (left / row.every))).round
        "#{'▰' * gone}#{'▱' * (10 - gone)}  consulta #{row.checks} en #{Ui.clock(left)}"
      end
    end
  end
end
