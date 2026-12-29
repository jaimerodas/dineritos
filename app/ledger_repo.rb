# frozen_string_literal: true

module Dineritos
  # /ledger/repo, "Repositorio": the main file of the current ledger, its remote and an export.
  # A ledger with an origin never gets a deploy key here: its pulls already work, and a
  # new key would replace the one that its remote trusts.
  class App
    get('/ledger/repo') { ledger_repo_page }

    # The app appends to the main file, so it is one of the files that the page lists. A file with
    # no transactions (account_opens.beancount) would leave every report at zero.
    post '/ledger/main' do
      main = params[:main_file].to_s
      unless main_files.include?(main)
        halt 422, ledger_repo_page(error: 'El archivo principal es un .beancount en la raíz del ledger.')
      end
      if transactions?(Ledger.current.main_file) && !transactions?(main)
        halt 422, ledger_repo_page(error: "Desde #{main} no se llega a ninguna transacción: los reportes quedarían " \
                                          'vacíos. El archivo principal no cambió.')
      end

      save_ledger(main_file: main)
      redirect '/ledger/repo?notice=main', 303
    rescue LedgerRepo::Error => e
      status 502
      ledger_repo_page(error: not_pushed(e))
    end

    # The first step of a remote: the key, which the page then shows with the URL form.
    post '/ledger/key' do
      Ledger.lock do
        halt 409, 'Este ledger ya tiene un remoto.' if self.class.repo.origin
        LedgerRepo.keygen(Ledger.current.deploy_key) unless File.exist?(Ledger.current.deploy_key)
      end
      redirect '/ledger/repo', 303
    end

    # Without the key, ssh would push with whatever key it finds.
    post '/ledger/remote' do
      url = params[:url].to_s.strip
      Ledger.lock do
        halt 409, 'Este ledger ya tiene un remoto.' if self.class.repo.origin
        halt 409, 'Falta la llave del ledger.' unless File.exist?(Ledger.current.deploy_key)
        self.class.repo.add_remote(url)
        Ledger.update(Ledger.current.id, remote_url: url)
      end
      redirect '/ledger/repo?notice=remote', 303
    rescue LedgerRepo::Error => e
      status 422
      ledger_repo_page(url: url, error: e.message)
    end

    # The name of the file keeps to ASCII letters, numbers, dots and dashes: Ñoño is Nono.
    # ponytail: the archive is built in memory, which a ledger of text files allows; stream
    # it if a ledger ever holds large files.
    get '/ledger/export' do
      name = Ledger.current.name.unicode_normalize(:nfkd).gsub(/\p{Mn}/, '').gsub(/[^\w.-]+/, '-')
      content_type 'application/gzip'
      attachment "#{name}.tar.gz"
      Ledger.lock { self.class.repo.archive }
    end

    helpers do
      # The choices for the main file: the .beancount files at the root of the ledger.
      def main_files
        dir = Config.ledger_dir
        Dir.glob('*.beancount', base: dir).select { |file| File.file?(File.join(dir, file)) }
      end

      # Whether the reports would find a transaction from this main file. A file that rledger
      # cannot read has none.
      def transactions?(main_file)
        Ledger.with(Ledger.current.with(main_file: main_file)) { !self.class.reports.first_date.nil? }
      rescue Reports::Error
        false
      end

      # The origin without the user and password that an HTTPS URL can carry. The key and
      # the URL form show only while there is no origin and the key exists.
      def ledger_repo_page(url: nil, error: nil)
        ledger = Ledger.current
        origin = self.class.repo.origin&.sub(%r{//[^/@]*@}, '//')
        key = File.read("#{ledger.deploy_key}.pub").chomp if !origin && File.exist?(ledger.deploy_key)
        erb :ledger_repo, locals: { ledger: ledger, origin: origin, key: key, url: url,
                                    notice: LEDGER_NOTICES[params['notice']], error: error }
      end
    end
  end
end
