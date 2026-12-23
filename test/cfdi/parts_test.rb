# frozen_string_literal: true

require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require_relative '../../cfdi/cli'

# The small parts of bin/cfdi: the screen, the two clients of other programs, and the upload.
class PartsTest < Minitest::Test
  include CfdiCli

  # A terminal that keeps what it gets.
  class Terminal < StringIO
    def tty? = true
  end

  # A keyboard: each key is a character of the text. As a terminal does, it shows the Enter
  # of a typed line on `screen`, but not the one of a secret.
  class Keyboard < StringIO
    attr_accessor :screen

    def tty? = true
    def getch(**) = getc
    def iflush = self
    def echo=(_on); end
    def gets(*) = super.tap { screen&.print("\n") unless @quiet }

    def noecho
      @quiet = true
      yield(self)
    ensure
      @quiet = false
    end
  end

  def keyboard(keys, screen) = Keyboard.new(keys).tap { |keyboard| keyboard.screen = screen }

  # What the escapes leave on the screen: the lines, with a block drawn over itself.
  def screen(text)
    lines = ['']
    row = 0
    text.scan(/\e\[(\d*)A|\e\[2K|\e\[J|\e\[\??[\d;]*[a-zA-Z]|\n|[^\e\n]+/m) do
      token = Regexp.last_match
      case token[0]
      when /\A\e\[\d*A/ then row -= token[1].to_i
      when "\e[2K" then lines[row] = ''
      when "\e[J" then lines[row..] = ['']
      when "\n" then lines[row += 1] ||= ''
      when /\A[^\e]/ then lines[row] += token[0]
      end
    end
    lines
  end

  def test_in_a_terminal_the_block_is_drawn_over_itself
    out = Terminal.new
    ui = Ui.new(output: out, env: {})

    ui.say('antes')
    ui.live([]) { ['uno: espera', 'dos: espera', 'tres'] }
    ui.live([]) { ['uno: listo', 'dos: espera', 'tres'] }
    ui.live([]) { ['uno: listo', 'dos: listo'] }
    ui.say('después')
    ui.live([]) { ['otra'] }

    assert_equal ['antes', 'uno: listo', 'dos: listo', 'después', 'otra', ''], screen(out.string)
    assert_includes ui.paint('x', :bold, :yellow), "\e[1;33mx\e[0m"
  end

  # The block is drawn again while the program does something else, so a clock in it runs.
  def test_in_a_terminal_the_block_goes_on_drawing_itself_until_it_is_cleared
    out = Terminal.new
    ui = Ui.new(output: out, env: {})
    frames = 0

    result = ui.spin('SAT', 'entrando…') do
      ui.live([]) { ["cuadro #{frames += 1}"] }
      sleep(0.35)
      :hecho
    end
    ui.say('fin')

    assert_equal :hecho, result
    assert_operator frames, :>=, 3
    assert_equal ['fin', ''], screen(out.string)
  end

  def test_into_a_file_there_are_no_colors_and_a_line_goes_once_per_change
    out = StringIO.new
    ui = Ui.new(output: out)

    ui.live(['uno: espera', 'dos: espera']) { flunk 'a file gets no frame' }
    ui.live(['uno: espera', 'dos: espera']) { flunk }
    ui.live(['uno: listo', 'dos: espera']) { flunk }

    assert_equal "uno: espera\ndos: espera\nuno: listo\n", out.string
    assert_equal 'x', ui.paint('x', :red)
    assert_equal 'x', Ui.new(output: Terminal.new, env: { 'NO_COLOR' => '1' }).paint('x', :red)
    assert_equal :hecho, ui.spin('SAT', 'entrando…') { :hecho }
  end

  def test_the_bar_the_clock_the_day_and_the_money
    ui = Ui.new(output: StringIO.new)

    assert_equal "#{'█' * 12}#{'░' * 12}", ui.bar(7, 14)
    assert_equal "#{'█' * 5}▎#{'░' * 18}", ui.bar(7, 32)
    assert_equal ['░' * 24, '█' * 24, '█' * 24], [ui.bar(0, 9), ui.bar(9, 9), ui.bar(0, 0)]
    assert_equal 'uno dos', ui.edge('uno', 'dos').squeeze(' ')
    assert_equal 78, ui.edge('uno', 'dos').size
    assert_equal "#{'x' * 80}  dos", ui.edge('x' * 80, 'dos')
    assert_equal(['0:00', '0:42', '12:05', '3 h 12 min'], [-3, 42, 725, 11_530].map { |seconds| Ui.clock(seconds) })
    assert_equal '06 dic 2026', Ui.day(Date.new(2026, 12, 6))
    assert_equal ['$1,249.00', '$48,210.50', '$0.99', '$1,000.00 USD'],
                 [Ui.money('1249.00'), Ui.money('48210.5'), Ui.money('0.99'), Ui.money('1000.00', 'USD')]
  end

  def test_the_questions_take_a_default_and_ask_again_for_a_number_that_is_not_one
    out = StringIO.new
    ui = Ui.new(input: StringIO.new("\n  otra  \n\nN\n9\nx\n2\n"), output: out)

    assert_equal %w[una otra], [ui.ask('¿Cuál?', default: 'una'), ui.ask('¿Cuál?', default: 'una')]
    assert_equal [true, false], [ui.yes?('¿Sí?'), ui.yes?('¿Sí?')]
    assert_equal 1, ui.choose('¿Cuál?', %w[a b])
    assert_includes out.string, '1. a'
  end

  # With a keyboard: Enter takes what is marked, the arrows move the mark, a letter or a
  # number picks at once, and each answered question is one line.
  def test_with_a_keyboard_the_questions_move_with_the_arrows_and_become_one_line
    out = Terminal.new
    ui = Ui.new(input: keyboard("\r\e[C\rn\r\e[B\e[B\e[A\r3x\e[D\rhola\n\nclave\n", out), output: out, env: {})

    assert_equal [true, false, false, false], [ui.yes?('¿Uno?'), ui.yes?('¿Dos?'), ui.yes?('¿Tres?'),
                                               ui.yes?('¿Cuatro?', default: false)]
    assert_equal [1, 2, 2], [ui.choose('¿Cuál?', %w[a b c]), ui.choose('¿Y cuál?', %w[a b c]),
                             ui.choose('¿Y ahora?', %w[a b c])]
    assert_equal %w[hola una clave], [ui.ask('¿Qué?'), ui.ask('¿Qué más?', default: 'una'), ui.secret('¿Secreto?')]
    assert_equal ['  ✓ ¿Uno? Sí', '  ✓ ¿Dos? No', '  ✓ ¿Tres? No', '  ✓ ¿Cuatro? No', '  ✓ ¿Cuál? b', '  ✓ ¿Y cuál? c',
                  '  ✓ ¿Y ahora? c', '  ✓ ¿Qué? hola', '  ✓ ¿Qué más? una', '  ✓ ¿Secreto? ••••••••', ''],
                 screen(out.string)
    refute_includes out.string, 'clave'
    assert_raises(Interrupt) { Ui.new(input: Keyboard.new("\u0003"), output: Terminal.new).yes?('¿Sí?') }
  end

  # Under the block of a run, a question goes when it is answered, and the block stays whole.
  def test_a_question_under_the_block_leaves_no_line
    out = Terminal.new
    ui = Ui.new(input: keyboard("clave\n", out), output: out, env: {})

    ui.live([]) { %w[uno dos] }
    ui.secret('¿Secreto?')
    ui.live([]) { %w[uno tres] }
    ui.say('fin')

    assert_equal ['uno', 'tres', 'fin', ''], screen(out.string)
  end

  def test_the_board_gives_each_row_a_clock_and_the_lines_under_it_until_it_ends
    now = Time.new(2026, 12, 10, 12, 0, 0)
    out = StringIO.new
    board = Board.new(Ui.new(output: out), 'prueba', now: -> { now })
    fast = board.row('Dineritos', 'preguntando…')
    board.finish(fast, :ok, 'dineritos.example.com')
    slow = board.row('Recibidas', 'el SAT la prepara')
    slow.extra = -> { 'consulta 2 en 0:10' }
    board.note(:skip, 'Subida', 'nada nuevo que subir')
    now += 100

    lines = board.lines
    assert_match(/\A  DINERITOS  prueba +1:40\z/, lines[1])
    assert_equal '  ✓ Dineritos     dineritos.example.com', lines[3], 'a row that took no time has no clock'
    assert_match(/\A  ⠙ Recibidas     el SAT la prepara +1:40\z/, lines[4])
    assert_equal "#{' ' * 18}consulta 2 en 0:10", lines[5]
    assert_equal ['  – Subida        nada nuevo que subir', '', "  #{Board::HINT}", ''], lines[6..]

    board.close
    now += 50
    assert_equal(['  · Recibidas     el SAT la prepara', '  – Subida        nada nuevo que subir', ''],
                 board.lines[4..].map { |line| line.sub(/ +1:40\z/, '') })
    assert_match(/prueba +1:40\z/, board.lines[1], 'the clocks stop')
    assert_includes out.string, "  · Recibidas     el SAT la prepara\n"
  end

  def test_dineritos_reads_the_days_and_says_when_the_token_is_not_one_for_invoices
    calls = []
    answers = [[200, '{"rfc":"PEPJ800101AB1","recibidos":"2026-12-04"}'], [401, '{"error":"unauthorized"}'],
               [500, 'boom']]
    dineritos = Dineritos.new('https://x.example', 'tok', request: lambda { |method, body|
      calls << [method, body]
      answers[calls.size - 1]
    })

    assert_equal({ 'rfc' => 'PEPJ800101AB1', 'recibidos' => '2026-12-04' }, dineritos.latest)
    assert_includes assert_raises(Dineritos::Error) { dineritos.latest }.message, 'debe ser uno para «Subir facturas»'
    assert_equal 'Dineritos respondió 500: boom', assert_raises(Dineritos::Error) { dineritos.latest }.message
    assert_equal [[:get, nil]] * 3, calls
  end

  # The bucket of Dineritos fails now and then: the same document goes again, three times at most.
  def test_an_upload_tries_a_502_three_times
    codes = [502, 502, 201, 422, 502, 502, 502]
    dineritos = Dineritos.new('https://x.example', 'tok', pause: 0, request: lambda { |_, _|
      code = codes.shift
      [code, code == 422 ? '{"error":"no es XML"}' : '{"uuid":"a"}']
    })

    assert_equal Dineritos::Sent.new(:new, { 'uuid' => 'a' }), dineritos.upload('<a/>')
    assert_equal Dineritos::Sent.new(:rejected, { 'error' => 'no es XML' }), dineritos.upload('hola')
    assert_includes assert_raises(Dineritos::Error) { dineritos.upload('<a/>') }.message, 'Dineritos respondió 502'
    assert_empty codes
  end

  def test_1password_gives_the_error_of_op_without_its_date
    run = lambda { |*arguments|
      arguments.first == 'read' ? ["[ERROR] 2026/12/10 10:00:00 \"x\" isn't an item\n", false] : ['[]', true]
    }
    one_password = OnePassword.new(run: run)

    assert_equal %("x" isn't an item), assert_raises(OnePassword::Error) { one_password.read('op://a/x/y') }.message
    assert_empty one_password.search('x')
    assert OnePassword.reference?('op://a/b/c')
    refute OnePassword.reference?('~/efirma/mi.cer')
  end

  def test_the_summary_lists_the_new_documents_and_why_one_was_refused
    out = StringIO.new
    detail = { 'fecha' => '2026-12-08', 'clase' => 'retencion', 'tipo' => '16', 'direccion' => 'recibido',
               'nombre' => 'BANCO DE EJEMPLO CON UN NOMBRE MUY LARGO, S.A.', 'total' => '600.00', 'moneda' => 'USD' }
    results = Hash.new { |_, xml| Dineritos::Sent.new(:new, detail.merge('fecha' => "2026-11-#{xml[/\d+/]}")) }
    results['<malo/>'] = Dineritos::Sent.new(:rejected, { 'error' => 'El documento no es de PEPJ800101AB1' })
    results['<viejo/>'] = Dineritos::Sent.new(:known, {})
    dineritos = Object.new
    dineritos.define_singleton_method(:upload) { |xml| results[xml] }

    Dir.mktmpdir do |folder|
      (10..41).each { |day| File.write(File.join(folder, "#{day}.xml"), "<doc#{day}/>") }
      File.write(File.join(folder, 'malo.xml'), '<malo/>')
      File.write(File.join(folder, 'viejo.xml'), '<viejo/>')
      upload = Upload.new(dineritos: dineritos, board: Board.new(Ui.new(output: out), 'prueba'))
      upload.send_all([folder])
      upload.summary
    end

    assert_includes out.string, '32 nuevas · 1 que ya estaba · 1 rechazada'
    assert_includes out.string,
                    '2026-11-41  recibida  BANCO DE EJEMPLO CON UN NOMBRE MU…  retención           $600.00 USD'
    assert_equal 30, out.string.scan('retención').size
    assert_includes out.string, 'y 2 más'
    assert_includes out.string, 'malo.xml: El documento no es de PEPJ800101AB1'
  end
end
