# frozen_string_literal: true

require 'date'
require 'fileutils'
require_relative 'settings'
require_relative 'vault'
require_relative 'dineritos'
require_relative 'sat'
require_relative 'ui'

module CfdiCli
  # The first run: four questions, each checked on the spot, so a wrong answer shows now and
  # not after the SAT has prepared a request. It saves the settings and offers a test with
  # the SAT that spends nothing: a request for a list (Metadata), which has no limit.
  class Setup
    FOLDER = '~/Documents/Facturas del SAT'
    DEPLOY = File.expand_path('../config/deploy.yml', __dir__)
    FAILURES = [Efirma::Invalid, OnePassword::Error, Dineritos::Error].freeze

    # The host that this copy of the repo deploys to (the proxy of config/deploy.yml): what
    # the first question proposes.
    def self.host(deploy = DEPLOY)
      File.read(deploy)[/^proxy:\n(?:[ \t]+.*\n|\n)*?[ \t]+host:[ \t]*([\w.-]+)/, 1]
    rescue SystemCallError
      nil
    end

    # `dineritos` and `sat` make the two clients: the tests give their own.
    def initialize(screen:, one_password: OnePassword.new, dineritos: Dineritos.method(:new), sat: Sat.method(:new))
      @ui = screen
      @one_password = one_password
      @dineritos = dineritos
      @sat = sat
    end

    def run(settings = Settings.new)
      @ui.note('Vamos a dejarlo listo. Son cuatro preguntas, y solo esta vez.')
      settings.url = url(settings.url)
      efirma = retrying { ask_efirma(settings) }
      retrying { ask_token(settings, efirma) }
      settings.folder = folder(settings.folder)
      settings.save
      @ui.report(:ok, 'Listo', "guardé dónde está cada cosa en #{Settings.path}")
      offer_test(efirma)
      settings
    end

    private

    # Asks again while the answer does not work, and says why it did not.
    def retrying
      yield
    rescue *FAILURES => e
      @ui.report(:no, 'No sirvió', e.message)
      retry
    end

    def vault(settings) = Vault.new(settings, screen: @ui, one_password: @one_password)
    def picker = Picker.new(@ui, @one_password)

    def url(known)
      @ui.heading('1 de 4 · Dineritos')
      answer = @ui.ask('¿En qué dirección está tu Dineritos?', default: known || Setup.host)
      return url(known) if answer.empty?

      (answer.match?(%r{\Ahttps?://}) ? answer : "https://#{answer}").chomp('/')
    end

    def ask_efirma(settings)
      @ui.heading('2 de 4 · Tu e.firma')
      @in_one_password = @ui.yes?('¿La tienes en 1Password?')
      @in_one_password ? picker.pick(settings, Picker::EFIRMA) : files(settings)
      efirma = @ui.spin('e.firma', 'abriendo…') { vault(settings).efirma }
      @ui.report(:ok, 'e.firma', "#{efirma.name} · #{efirma.rfc} · vence el #{Ui.day(efirma.expires.to_date)}")
      efirma
    end

    def files(settings)
      settings.cer = @ui.ask('¿Dónde está tu certificado (.cer)?', default: settings.cer)
      settings.key = @ui.ask('¿Y tu llave (.key)?', default: settings.key)
      settings.password = nil
      @ui.note('Su contraseña te la pido en cada corrida, y no se guarda.')
    end

    def ask_token(settings, efirma)
      @ui.heading('3 de 4 · El token de Dineritos')
      @ui.note("Créalo en #{settings.url}/tokens, para «Subir facturas».")
      if @in_one_password && @ui.yes?('¿Lo guardaste en 1Password?') then picker.pick(settings, Picker::TOKEN)
      else settings.token = @ui.secret('Pega el token')
      end
      same_person(ledger_of(settings), efirma.rfc)
    end

    def ledger_of(settings)
      @ui.spin('Dineritos', 'preguntando de quién es el token…') do
        @dineritos.call(settings.url, vault(settings).token).latest['rfc']
      end
    end

    def same_person(ledger, efirma)
      unless ledger == efirma
        raise Dineritos::Error,
              "Ese token es del ledger de #{ledger || 'nadie: falta su RFC'}, y tu e.firma es de #{efirma}"
      end
      @ui.report(:ok, 'Dineritos', "el token abre el ledger de #{ledger}")
    end

    def folder(known)
      @ui.heading('4 de 4 · Los zips')
      @ui.note('El SAT entrega los XML de unos días solo dos veces, así que los zips se guardan.')
      File.expand_path(@ui.ask('¿En qué carpeta?', default: known || FOLDER)).tap { |path| FileUtils.mkdir_p(path) }
    end

    def offer_test(efirma)
      @ui.note('Una prueba con el SAT pide solo una lista de la última semana, y no gasta nada.')
      try_the_sat(@sat.call(efirma)) if @ui.yes?('¿Lo probamos con el SAT?')
      @ui.say
    end

    # A request that is like one that the SAT prepares (5005) proves the same as a new one.
    def try_the_sat(sat)
      @ui.spin('SAT', 'entrando con tu e.firma…') { sat.sign_in }
      @ui.report(:ok, 'SAT', 'aceptó tu e.firma')
      presented = probe(sat)
      return @ui.report(:ok, 'SAT', 'aceptó una solicitud de prueba') if %w[5000 5005].include?(presented.code)

      @ui.report(:no, 'SAT', "no aceptó la solicitud de prueba: #{presented.message} (#{presented.code})")
    rescue Sat::Error => e
      @ui.report(:no, 'SAT', e.message)
    end

    def probe(sat)
      @ui.spin('SAT', 'presentando una solicitud de prueba…') do
        sat.present('recibidos', Date.today - 7, Date.today - 1, 'Metadata')
      end
    end

    # Finds in 1Password where a secret is: the person says a part of the name of the item,
    # and its field or file is the one that looks like the secret, or the one that they pick.
    class Picker
      # setting => its name and what it looks like among the fields and the files of an item.
      EFIRMA = { cer: ['Certificado', ->(choice) { choice.file && choice.label.match?(/\.cer\z/i) }],
                 key: ['Llave', ->(choice) { choice.file && choice.label.match?(/\.key\z/i) }],
                 password: ['Contraseña',
                            ->(choice) { !choice.file && choice.label.match?(/contrase|password|clave/i) }] }.freeze
      TOKEN = { token: ['Token',
                        ->(choice) { !choice.file && choice.label.match?(/token|credential|credencial/i) }] }.freeze
      ELSEWHERE = 'Está en otro elemento'

      def initialize(screen, one_password)
        @ui = screen
        @one_password = one_password
      end

      # Sets each of `parts` of the settings to the reference of its field or file.
      def pick(settings, parts)
        @choices = item_choices
        parts.each do |setting, (name, looks_like)|
          choice = choice_for(name, looks_like)
          @ui.report(:ok, name, "«#{choice.label}»")
          settings[setting] = choice.reference
        end
      end

      private

      def choice_for(name, looks_like)
        guess = @choices.find(&looks_like) and return guess
        picked = @ui.choose("¿Cuál es: #{name.downcase}?", @choices.map(&:label) + [ELSEWHERE])
        return @choices[picked] if picked < @choices.size

        @choices = item_choices
        choice_for(name, looks_like)
      end

      def item_choices
        name = @ui.ask('¿Cómo se llama en 1Password? (basta una parte del nombre)')
        found = @ui.spin('1Password', 'buscando…') { @one_password.search(name) }
        return fields(found.first) if found.size == 1
        return fields(found[@ui.choose('¿Cuál?', found.map { |item| title(item) })]) if found.any?

        @ui.report(:no, '1Password', 'no hay un elemento con ese nombre')
        item_choices
      end

      def fields(item) = @ui.spin('1Password', 'leyendo qué tiene…') { @one_password.choices(item) }
      def title(item) = "#{item['title']} (#{item.dig('vault', 'name')})"
    end
  end
end
