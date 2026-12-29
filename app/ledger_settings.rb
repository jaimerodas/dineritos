# frozen_string_literal: true

module Dineritos
  # /ledger, "General": the name of the current ledger, its RFC and the way to its delete.
  class App
    LEDGER_NOTICES = { 'name' => 'Nombre guardado.', 'rfc' => 'RFC guardado.', 'main' => 'Archivo principal guardado.',
                       'remote' => 'Remoto conectado.' }.freeze

    get('/ledger') { ledger_settings_page }

    post '/ledger/name' do
      name = Ledger.clean_name(params[:name])
      halt 422, ledger_settings_page(error: 'Falta el nombre del ledger.') if name.empty?

      save_ledger(name: name)
      redirect '/ledger?notice=name', 303
    rescue LedgerRepo::Error => e
      status 502
      ledger_settings_page(error: not_pushed(e))
    end

    # Whose tax documents the ledger takes (Cfdis). Each document keeps the side that the RFC
    # had in it, so the RFC stays once the ledger has documents.
    post '/ledger/rfc' do
      rfc = params[:rfc].to_s.strip.upcase
      if rfc_fixed?
        halt 422, ledger_settings_page(error: 'Este ledger ya tiene facturas de su RFC: no se puede cambiar.')
      end

      Ledger.update(Ledger.current.id, rfc: (rfc unless rfc.empty?))
      redirect '/ledger?notice=rfc', 303
    rescue ArgumentError
      status 422
      ledger_settings_page(error: "#{rfc} no es un RFC.")
    end

    helpers do
      def rfc_fixed? = Cfdis.years(Ledger.current.id).any?

      def not_pushed(error) = "Guardado en el servidor, pero no se pudo subir: #{error.message}"
    end

    helpers do
      def ledger_settings_page(error: nil)
        erb :ledger_settings, locals: { ledger: Ledger.current, notice: LEDGER_NOTICES[params['notice']], error: error }
      end
    end

    helpers do
      # The row, then the name as `option "title"` of the main file: a new name, or a main
      # file that may not have it. The row is the name, so it stays when git fails, and the
      # commit goes up with the next push.
      def save_ledger(**fields)
        Ledger.update(Ledger.current.id, **fields)
        Ledger.current = Ledger.find(Ledger.current.id)
        commit_title
      end

      def commit_title
        Ledger.lock do
          # The row changed already, so this commit cannot wait with the held saves.
          Pending.flush(self.class.repo)
          NewLedger.write_title(Config.main_file, Ledger.current.name)
          self.class.repo.commit_and_push('Nombre del ledger')
        end
      end
    end
  end
end
