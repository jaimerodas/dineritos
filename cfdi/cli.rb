# frozen_string_literal: true

require_relative 'setup'
require_relative 'requests'
require_relative 'download'
require_relative 'upload'
require_relative 'board'

module CfdiCli
  # bin/cfdi: brings a person's tax documents from the SAT to Dineritos.
  class Cli
    USAGE = <<~TEXT
      bin/cfdi                         baja del SAT lo que le falta a Dineritos, y lo sube
      bin/cfdi configurar              pregunta otra vez dónde está cada cosa
      bin/cfdi subir <zip o carpeta>…  sube XML que ya tienes
    TEXT
    FAILURES = [Efirma::Invalid, OnePassword::Error, Dineritos::Error, Sat::Error, Packages::Error].freeze
    SOON = 60 # days before the e.firma ends
    LONG = 60 # seconds of a run after which its end is worth a notification
    NOTICE = 'display notification "El SAT terminó: subiendo tus facturas" with title "Dineritos"'
    PARTIAL = 'El SAT no dio todo lo que se le pidió: corre esto otra vez más tarde'
    STOPPED = "  Lo dejo aquí. Lo que el SAT prepara sigue en espera: la próxima corrida continúa.\n\n"

    # `clients` makes the two clients (see Setup), and `timing` is the clock and the wait
    # of a run: the tests give their own.
    def initialize(screen: Ui.new, one_password: OnePassword.new, timing: {}, **clients)
      @ui = screen
      @one_password = one_password
      @timing = { now: Time.method(:now), pause: Kernel.method(:sleep) }.merge(timing)
      @clients = { dineritos: Dineritos.method(:new), sat: Sat.method(:new) }.merge(clients)
    end

    # Runs a command and gives the exit status: 0 when everything went.
    def call(arguments)
      action = action_for(*arguments) or return ended(2, USAGE)
      action.call
      ended(0)
    rescue *FAILURES => e
      ended(1, "#{@ui.line(:no, 'No se pudo', e.message)}\n\n", :no)
    rescue Interrupt
      ended(130, STOPPED)
    ensure
      @ui.release
    end

    private

    # A run starts with the settings, so the first run asks its questions before its screen.
    def action_for(command = nil, *rest)
      case command
      when nil then -> { settings && sync }
      when 'configurar' then method(:configure)
      when 'subir' then -> { settings && send_all(connected, rest) } unless rest.empty?
      end
    end

    # The row that did not finish gets `mark`: a failure, or a wait that goes on.
    def ended(status, text = nil, mark = :wait)
      @board&.close(mark)
      @ui.say(text) if text
      status
    end

    def settings = @settings ||= Settings.load || configure
    def vault = Vault.new(settings, screen: @ui, one_password: @one_password)
    def dineritos = @clients[:dineritos].call(settings.url, vault.token)
    def board = @board ||= Board.new(@ui, 'facturas del SAT', now: @timing[:now])

    def configure
      @ui.title('configuración')
      @settings = Setup.new(screen: @ui, one_password: @one_password, **@clients).run(Settings.load || Settings.new)
    end

    def sync
      efirma = opened
      dineritos, latest = ledger(efirma)
      requests = Requests.new(settings.folder)
      rows = download(efirma, requests, latest)
      send_pending(dineritos, requests)
      raise Sat::Error, PARTIAL if rows.any? { |row| row.mark == :no }
    end

    def opened
      doing = OnePassword.reference?(settings.cer) ? 'esperando a 1Password…' : 'abriendo…'
      efirma = board.step('e.firma', doing) { named(vault.efirma) }
      days = ((efirma.expires - Time.now) / 86_400).floor
      board.note(:warn, 'e.firma', "vence en #{days} días: renuévala en el SAT antes") if days < SOON
      efirma
    end

    def named(efirma) = [efirma, "#{efirma.name} · #{efirma.rfc}"]
    def connected = board.step('Dineritos', 'abriendo el token…') { [dineritos, URI(settings.url).host] }

    # The client and the days of the ledger's latest documents. The token and the e.firma
    # must be of one person.
    def ledger(efirma)
      board.step('Dineritos', 'preguntando qué le falta…') do
        client = dineritos
        latest = client.latest
        unless latest['rfc'] == efirma.rfc
          raise Dineritos::Error, "El token es del ledger de #{latest['rfc'] || 'nadie: falta su RFC'}, " \
                                  "y la e.firma es de #{efirma.rfc}"
        end
        [[client, latest], URI(settings.url).host]
      end
    end

    # The SAT can take long, and the person is elsewhere by then: macOS tells them.
    def download(efirma, requests, latest)
      started = Time.now
      rows = Download.new(sat: @clients[:sat].call(efirma), requests: requests, board: board,
                          pause: @timing[:pause]).run(latest)
      notify if Time.now - started > LONG && RUBY_PLATFORM.include?('darwin')
      rows
    end

    def notify = system('osascript', '-e', NOTICE, err: File::NULL)

    # The zips that Dineritos does not have: the ones of this run, and the ones that an
    # earlier run could not send.
    def send_pending(dineritos, requests)
      pending = requests.pending
      return board.note(:skip, 'Subida', 'nada nuevo que subir') if pending.empty?

      send_all(dineritos, pending.map { |_, package| requests.zip(package) })
      pending.each { |request, package| request['uploaded'] << package }
      requests.save
    end

    # The list of what went is under the board, also when Dineritos stopped in the middle.
    def send_all(dineritos, sources)
      upload = Upload.new(dineritos: dineritos, board: board)
      upload.send_all(sources)
    ensure
      board.close
      upload&.summary
      @ui.say("\n  #{@ui.paint("#{settings.url}/facturas", :cyan)}\n\n")
    end
  end
end
