# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'stringio'
require_relative '../../cfdi/cli'

# bin/cfdi from the first run to the upload, with a fake 1Password, a fake SAT and a fake
# Dineritos. The e.firma is the throwaway one of test/fixtures/sat.
class CliTest < Minitest::Test
  include CfdiCli

  FIXTURES = File.expand_path('../fixtures/sat', __dir__)
  RFC = 'PEPJ800101AB1'
  ITEMS = [{ 'id' => 'item1', 'title' => 'e.firma SAT', 'vault' => { 'id' => 'vault1', 'name' => 'Personal' } },
           { 'id' => 'item2', 'title' => 'Dineritos', 'vault' => { 'id' => 'vault1', 'name' => 'Personal' } }].freeze
  DETAILS = { 'item1' => { 'fields' => [{ 'id' => 'password', 'label' => 'contraseña', 'value' => 'x',
                                          'reference' => 'op://Personal/e.firma SAT/contraseña' },
                                        { 'id' => 'notesPlain', 'label' => 'notesPlain' }],
                           'files' => [{ 'id' => 'file1', 'name' => 'persona.cer' },
                                       { 'id' => 'file2', 'name' => 'Claveprivada_FIEL.key' }] },
              'item2' => { 'fields' => [{ 'id' => 'username', 'label' => 'username', 'value' => 'yo' },
                                        { 'id' => 'credential', 'label' => 'token', 'value' => 'x' }] } }.freeze
  SECRETS = { 'op://vault1/item1/file1' => File.binread("#{FIXTURES}/efirma.cer"),
              'op://vault1/item1/file2' => File.binread("#{FIXTURES}/efirma.key"),
              'op://Personal/e.firma SAT/contraseña' => 'secreto-de-prueba',
              'op://vault1/item2/credential' => "tok-1\n" }.freeze

  class FakeDineritos
    attr_reader :sent
    attr_accessor :latest, :down

    def initialize
      @latest = { 'rfc' => RFC, 'recibidos' => '2026-12-04', 'emitidos' => '2026-11-01', 'retenciones' => nil }
      @sent = []
    end

    def upload(xml)
      raise CfdiCli::Dineritos::Error, 'No hubo respuesta de Dineritos' if down

      @sent << xml
      detail = { 'fecha' => '2026-12-08', 'clase' => 'cfdi', 'tipo' => 'I', 'direccion' => 'recibido',
                 'nombre' => 'TIENDA DE EJEMPLO', 'total' => '1249.00', 'moneda' => 'MXN' }
      CfdiCli::Dineritos::Sent.new(@sent.count(xml) == 1 ? :new : :known, detail)
    end
  end

  class FakeSat
    attr_reader :presented
    attr_accessor :refusal

    def initialize(zip)
      @zip = zip
      @presented = []
    end

    def sign_in = nil

    def present(kind, from, to, type = 'CFDI')
      @presented << [kind, from.to_s, to.to_s, type]
      return refusal if refusal && kind == 'emitidos'

      CfdiCli::Sat::Presented.new("id-#{kind}", '5000', 'Solicitud Aceptada')
    end

    def status(kind, _id)
      if kind == 'recibidos'
        CfdiCli::Sat::Status.new(:done, '5000', 2, ['PAQ_01'],
                                 'ok')
      else
        CfdiCli::Sat::Status.new(:rejected, '5004', 0, [], 'nada')
      end
    end

    def download(_kind, _package) = @zip
  end

  def setup
    @home = Dir.mktmpdir
    @before = ENV.to_h.slice('XDG_CONFIG_HOME')
    ENV['XDG_CONFIG_HOME'] = File.join(@home, 'config')
    @dineritos = FakeDineritos.new
    @sat = FakeSat.new(zip('uno.xml' => '<uno/>', 'dos.xml' => '<dos/>'))
    @op_calls = []
  end

  def teardown
    ENV['XDG_CONFIG_HOME'] = @before['XDG_CONFIG_HOME']
    FileUtils.rm_rf(@home)
  end

  def zip(files)
    Dir.mktmpdir do |dir|
      files.each { |name, text| File.write(File.join(dir, name), text) }
      system('zip', '-q', '-j', File.join(dir, 'p.zip'), *files.keys.map do |name|
        File.join(dir, name)
      end, exception: true)
      return File.binread(File.join(dir, 'p.zip'))
    end
  end

  def op(*arguments)
    @op_calls << arguments
    case arguments.first(2)
    in ['item', 'list'] then [JSON.generate(ITEMS), true]
    in ['item', 'get'] then [JSON.generate(DETAILS.fetch(arguments[2])), true]
    in ['read', _] then if SECRETS.key?(arguments.last)
                          [SECRETS[arguments.last],
                           true]
                        else
                          ['[ERROR] 2026/12/10 10:00:00 no item', false]
                        end
    end
  end

  # Runs bin/cfdi with what the person types, one answer per line. The output is in @out.
  def cfdi(*arguments, typed: '')
    @out = StringIO.new
    ui = Ui.new(input: StringIO.new(typed), output: @out)
    now = Time.now
    Cli.new(screen: ui, one_password: OnePassword.new(run: method(:op)), dineritos: ->(*) { @dineritos },
            sat: ->(_efirma) { @sat }, timing: { now: -> { now }, pause: ->(seconds) { now += seconds } })
       .call(arguments)
  end

  def answers(folder = File.join(@home, 'zips'))
    ['dineritos.example.com/', 's', 'firma', 's', 'diner', folder, 's'].join("\n")
  end

  def saved = JSON.parse(File.read(Settings.path))

  def test_the_first_run_asks_checks_and_keeps_only_where_each_secret_is
    status = cfdi('configurar', typed: answers)

    assert_equal 0, status, @out.string
    assert_equal({ 'url' => 'https://dineritos.example.com', 'folder' => File.join(@home, 'zips'),
                   'cer' => 'op://vault1/item1/file1', 'key' => 'op://vault1/item1/file2',
                   'password' => 'op://Personal/e.firma SAT/contraseña',
                   'token' => 'op://vault1/item2/credential' }, saved)
    assert_equal '100600', File.stat(Settings.path).mode.to_s(8)
    assert_includes @out.string, "PERSONA DE EJEMPLO · #{RFC} · vence el"
    assert_includes @out.string, "el token abre el ledger de #{RFC}"
    assert_includes @out.string, 'aceptó una solicitud de prueba'
    assert_equal [['recibidos', (Date.today - 7).to_s, (Date.today - 1).to_s, 'Metadata']], @sat.presented
    refute_includes File.read(Settings.path), 'secreto-de-prueba'
  end

  def test_without_1password_the_files_are_paths_and_the_password_is_asked_each_time
    typed = ['dineritos.example.com', 'n', "#{FIXTURES}/efirma.cer", "#{FIXTURES}/efirma.key", 'secreto-de-prueba',
             'tok-2', File.join(@home, 'zips'), 'n'].join("\n")

    assert_equal 0, cfdi('configurar', typed: typed), @out.string
    assert_equal ["#{FIXTURES}/efirma.cer", "#{FIXTURES}/efirma.key", nil, 'tok-2'],
                 saved.values_at(*%w[cer key password token])
    assert_empty @op_calls
    assert_empty @sat.presented, 'the person said no to the test'
  end

  def test_a_wrong_answer_says_why_and_asks_again
    typed = ['dineritos.example.com', 'n', "#{FIXTURES}/efirma.cer", "#{FIXTURES}/efirma.key", 'mala',
             'n', "#{FIXTURES}/efirma.cer", "#{FIXTURES}/efirma.key", 'secreto-de-prueba', 'tok-2'].join("\n")

    @dineritos.define_singleton_method(:latest) do
      @asked = @asked.to_i + 1
      { 'rfc' => @asked == 1 ? 'OTRA800101AB1' : RFC }
    end
    typed = [typed, 'tok-3', File.join(@home, 'zips'), 'n'].join("\n")

    assert_equal 0, cfdi('configurar', typed: typed), @out.string
    assert_includes @out.string, 'La contraseña no abre la llave (.key)'
    assert_includes @out.string, "Ese token es del ledger de OTRA800101AB1, y tu e.firma es de #{RFC}"
    assert_equal 'tok-3', saved['token']
  end

  def test_a_run_asks_the_sat_for_what_dineritos_lacks_and_sends_it
    cfdi('configurar', typed: answers)
    @sat.presented.clear

    assert_equal 0, cfdi, @out.string

    yesterday = (Date.today - 1).to_s
    assert_equal [['recibidos', '2026-12-01', yesterday, 'CFDI'], ['emitidos', '2026-10-29', yesterday, 'CFDI'],
                  ['retenciones', (Date.today.prev_year(6) + 1).to_s, yesterday, 'CFDI']], @sat.presented
    assert_equal %w[<dos/> <uno/>], @dineritos.sent
    assert_includes @out.string, '2 nuevas'
    assert_includes @out.string, 'TIENDA DE EJEMPLO'
    assert_includes @out.string, '$1,249.00'
    assert_includes @out.string, 'https://dineritos.example.com/facturas'
    assert_equal 8, @op_calls.count { |call| call.first == 'read' }, 'four reads in the setup and four in the run'
  end

  # Dineritos went down in the middle: the zips stay, and the next run sends them first.
  def test_what_could_not_be_sent_goes_at_the_next_run
    cfdi('configurar', typed: answers)
    @dineritos.down = true

    assert_equal 1, cfdi
    assert_includes @out.string, 'No hubo respuesta de Dineritos'

    @dineritos.down = false
    @sat.presented.clear

    assert_equal 0, cfdi, @out.string
    assert_empty @sat.presented, 'the same days are not asked again'
    assert_equal %w[<dos/> <uno/>], @dineritos.sent
    assert_equal 0, cfdi
    assert_includes @out.string, 'nada nuevo que subir'
  end

  # What the SAT did give goes to Dineritos, and the exit status says that something is missing.
  def test_a_request_that_the_sat_refuses_fails_the_run_after_the_rest_went
    cfdi('configurar', typed: answers)
    @sat.refusal = Sat::Presented.new(nil, '5002', 'Se agotó')

    assert_equal 1, cfdi
    assert_includes @out.string, 'el SAT ya entregó esos días dos veces'
    assert_includes @out.string, '2 nuevas'
    assert_includes @out.string, 'El SAT no dio todo lo que se le pidió'
  end

  # With nobody at the keyboard, a question ends the run: it does not ask forever.
  def test_a_first_run_with_nobody_to_answer_stops
    assert_equal 130, cfdi(typed: "\n")
    refute_path_exists Settings.path
  end

  # The address that the first question proposes is the host of the deploy of this repo.
  def test_the_first_question_proposes_the_host_of_the_deploy
    deploy = File.join(@home, 'deploy.yml')
    File.write(deploy, "service: x\nservers:\n  web:\n    hosts:\n      - 10.0.0.1\n" \
                       "proxy:\n  ssl: true\n\n  host: dineritos.example.com\n  app_port: 9292\n")

    assert_equal 'dineritos.example.com', Setup.host(deploy)
    assert_nil Setup.host(File.join(@home, 'no-hay.yml'))
    File.write(deploy, "service: x\nproxy:\n  ssl: true\nother:\n  host: otro.example.com\n")
    assert_nil Setup.host(deploy)
  end

  def test_an_efirma_of_another_ledger_stops_before_the_sat
    cfdi('configurar', typed: answers)
    @sat.presented.clear
    @dineritos.latest = @dineritos.latest.merge('rfc' => 'OTRA800101AB1')

    assert_equal 1, cfdi
    assert_includes @out.string, "El token es del ledger de OTRA800101AB1, y la e.firma es de #{RFC}"
    assert_empty @sat.presented
  end

  def test_subir_sends_zips_and_folders_that_the_person_has
    cfdi('configurar', typed: answers)
    folder = File.join(@home, 'xml')
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, 'tres.XML'), '<tres/>')
    File.binwrite(File.join(@home, 'viejo.zip'), zip('uno.xml' => '<uno/>'))

    assert_equal 0, cfdi('subir', File.join(@home, 'viejo.zip'), folder), @out.string
    assert_equal %w[<tres/> <uno/>], @dineritos.sent.sort
    assert_equal 1, cfdi('subir', File.join(@home, 'no-hay.zip'))
    assert_includes @out.string, 'no es un zip ni una carpeta'
  end

  def test_anything_else_shows_the_usage
    assert_equal 2, cfdi('ayuda')
    assert_equal 2, cfdi('subir')
    assert_includes @out.string, 'bin/cfdi configurar'
  end
end
