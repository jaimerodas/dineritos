# frozen_string_literal: true

require 'io/console'
require 'monitor'
require_relative 'prompts'

module CfdiCli
  # How bin/cfdi writes a time, a day and an amount: Ui.clock, Ui.day, Ui.money.
  module Format
    MONTHS = %w[ene feb mar abr may jun jul ago sep oct nov dic].freeze

    # 0:42, 12:05, and "3 h 12 min" from the hour on.
    def clock(seconds)
      minutes, seconds = seconds.to_i.clamp(0..).divmod(60)
      minutes < 60 ? format('%<m>d:%<s>02d', m: minutes, s: seconds) : "#{minutes / 60} h #{minutes % 60} min"
    end

    # "06 dic 2026" of a date or of its ISO text.
    def day(date)
      year, month, day = date.to_s.split('-')
      "#{day} #{MONTHS[month.to_i - 1]} #{year}"
    end

    def money(amount, currency = 'MXN')
      whole, cents = format('%.2f', amount.to_f).split('.')
      "$#{whole.reverse.scan(/\d{1,3}/).join(',').reverse}.#{cents}#{" #{currency}" unless currency == 'MXN'}"
    end
  end

  # Where things go in a line of the screen: a bar, and a text at the right edge.
  module Layout
    PARTS = ['', '▏', '▎', '▍', '▌', '▋', '▊', '▉'].freeze # the last cell of a bar, in eighths
    WIDEST = 86

    # `right` at the right edge of the screen, when the two fit in a line.
    def edge(left, right)
      room = width - visible(left) - visible(right)
      room > 1 ? "#{left}#{' ' * room}#{right}" : "#{left}  #{right}"
    end

    def bar(done, total, cells = 24)
      eighths = total.zero? ? cells * 8 : cells * 8 * done / total
      filled = ('█' * (eighths / 8)) + PARTS[eighths % 8]
      "#{paint(filled, :yellow)}#{paint('░' * (cells - filled.size), :dim)}"
    end

    private

    # A terminal that does not say how wide it is counts as 80 columns.
    def width
      columns = @terminal && @output.respond_to?(:winsize) ? @output.winsize.last : 0
      [columns.positive? ? columns : 80, WIDEST].min - 2
    end

    def visible(text) = text.gsub(/\e\[[\d;]*m/, '').size
  end

  # What bin/cfdi writes in the terminal. In a terminal it has colors and a block of lines
  # that it draws again in place ten times a second, so a spinner and a clock run while the
  # program waits for something. Into a file or a pipe it writes plain lines, and a line of
  # the block only when what it says changes. The questions are in Prompts.
  class Ui
    include Prompts
    extend Format
    include Layout

    STYLES = { bold: 1, dim: 2, red: 31, green: 32, yellow: 33, blue: 34, cyan: 36 }.freeze
    SPINNER = %w[⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏].freeze
    MARKS = { ok: ['✓', :green], no: ['✗', :red], wait: ['·', :dim], skip: ['–', :dim], warn: ['!', :yellow] }.freeze
    LABEL = 13
    FRAME = 0.1 # seconds between two drawings of the block

    def initialize(input: $stdin, output: $stdout, env: ENV)
      @input = input
      @output = output
      @terminal = output.respond_to?(:tty?) && output.tty?
      @keys = @terminal && input.tty?
      @color = @terminal && !env.key?('NO_COLOR')
      @drawn = []
      @lock = Monitor.new
    end

    def paint(text, *styles) = @color ? "\e[#{STYLES.values_at(*styles).join(';')}m#{text}\e[0m" : text.to_s

    # A line after the block, which stays as it is from here on.
    def say(text = '')
      @lock.synchronize do
        settle
        @output.puts(text)
      end
    end

    def title(text) = say("\n  #{brand(text)}\n\n")
    def brand(text) = "#{paint('DINERITOS', :bold, :yellow)}  #{paint(text, :dim)}"
    def heading(text) = say("\n  #{paint(text, :bold)}")
    def note(text) = say("  #{paint(text, :dim)}")

    # One line of a list: a mark, a label of fixed width and what happened.
    def line(mark, label, text, tick = 0)
      sign, style = MARKS.fetch(mark) { [SPINNER[tick % SPINNER.size], :cyan] }
      "  #{paint(sign, style)} #{paint(label.to_s.ljust(LABEL), :bold)} #{text}"
    end

    def report(mark, label, text) = say(line(mark, label, text))

    # The block: the lines that `frame` gives, drawn over the ones of the last call and
    # then again and again, until something is said or cleared. `plain` is the same lines
    # without what changes each second: what a file gets, once per change.
    def live(plain, &frame)
      @lock.synchronize do
        next write(plain) unless @terminal

        hear(false) unless @frame
        @frame = frame
        redraw
        @ticker = Thread.new { tick } unless @ticker&.alive?
      end
    end

    # A line with a spinner and a clock while the given work runs. Then the line goes.
    def spin(label, text)
      started = Time.now
      turn = 0
      live([]) { [line(:spin, label, "#{text} #{paint(Ui.clock(Time.now - started), :dim)}", turn += 1)] }
      yield
    ensure
      clear
    end

    # Takes the block off the screen.
    def clear
      @lock.synchronize do
        overwrite(@drawn.size, []) if @frame
        settle
      end
    end

    # Ends the block and leaves it on the screen, with the terminal as it was.
    def release = @lock.synchronize { settle }

    private

    def write(plain)
      plain.each_with_index { |text, index| @output.puts(text) unless @drawn[index] == text }
      @drawn = plain
    end

    def tick
      loop do
        sleep(FRAME)
        @lock.synchronize { redraw if @frame }
      end
    end

    # The block ends: what comes next goes under it.
    def settle
      @output.print("\e[?25h") if @frame
      hear(true) if @frame
      @frame = nil
      @drawn = []
    end

    # While the block is on the screen, the terminal does not show what the person types:
    # the Enter of a person who waits would move the block. What they typed then is thrown
    # away, so it does not answer the next question.
    def hear(typing)
      return unless @keys

      @input.iflush if typing
      @input.echo = typing
    end

    def redraw
      lines = @frame.call
      @output.print("\e[?25l")
      overwrite(@drawn.size, lines)
      @drawn = lines
    end

    # Writes `lines` over the last `height` lines, and clears what is left under them. The
    # terminal cuts a long line instead of wrapping it, so the lines keep their count.
    def overwrite(height, lines)
      up = height.positive? ? "\e[#{height}A" : ''
      @output.print("\e[?7l#{up}#{lines.map { |text| "\e[2K#{text}\n" }.join}\e[J\e[?7h")
      @output.flush
    end
  end
end
