# frozen_string_literal: true

require_relative 'page'

module Dineritos
  # /, /ledgers and /ledgers/…: the user's ledgers, a new one, and the delete of one. A new ledger is
  # the template in a repo of its own, or the person's own repo: a deploy key first, then a
  # clone over SSH. The ledger of a /ledgers/<id>/ path belongs to the user, or the answer
  # is a 404. Only the delete lets the admin act on the ledger of another user.
  class Ledgers < Page
    MAX_LEDGERS = 5

    # One ledger opens. An own repo that is not connected yet has no pages, so it shows
    # in the list, with the link to finish it.
    get '/' do
      ledgers = Ledger.owned_by(user.id)
      return new_ledger_page if ledgers.empty?

      redirect "/l/#{ledgers.first.id}/" if ledgers.one? && connected?(ledgers.first)
      ledgers_page(ledgers)
    end

    # The list, also with one ledger, which / opens.
    get('/ledgers') { ledgers_page(Ledger.owned_by(user.id)) }

    get('/ledgers/new') { new_ledger_page }

    post '/ledgers' do
      ledger = NewLedger.create(owner_id: user.id, name: ledger_name)
      redirect "/l/#{ledger.id}/upload", 303
    end

    get('/ledgers/repo') { new_ledger_page(:ledgers_repo) }

    post '/ledgers/repo' do
      ledger = Ledger.create(owner_id: user.id, name: ledger_name(:ledgers_repo))
      redirect "/ledgers/#{ledger.id}/connect", 303
    end

    get('/ledgers/:id/connect') { connect_page(unconnected_ledger) }

    post '/ledgers/:id/connect' do
      ledger = unconnected_ledger
      url = params[:url].to_s.strip
      Ledger.lock(ledger.id) do
        halt(*LedgerScope.not_found) if connected?(ledger) # a second click, after the first one connected it
        connect(ledger, url)
      end
      drop_starter
      redirect "/l/#{ledger.id}/", 303
    rescue LedgerRepo::Error => e
      status 422
      connect_page(ledger, url: url, error: e.message)
    end

    # The page says what goes and what stays, and the person types the name of the ledger.
    get('/ledgers/:id/delete') { delete_page(ledger_to_delete) }

    post '/ledgers/:id/delete' do
      ledger = ledger_to_delete
      unless params[:confirm].to_s.strip == ledger.name
        halt 422, delete_page(ledger, error: "Para borrarlo, escribe el nombre del ledger: #{ledger.name}")
      end
      halt 409, delete_page(ledger, error: BUSY) if busy?(ledger)

      destroy_ledger(ledger)
      redirect "#{mine?(ledger) ? '/ledgers' : person_page(ledger)}?notice=ledger_deleted", 303
    rescue S3::Error => e
      halt 502, delete_page(ledger, error: "#{BUCKET_FAILED} (#{e.message})")
    end

    helpers do
      def ledgers_page(ledgers)
        erb :ledgers, locals: { ledgers: ledgers, notice: ('Ledger borrado.' if params['notice'] == 'ledger_deleted') }
      end

      # A name for an empty ledger, or with :ledgers_repo for the person's own repo.
      def new_ledger_page(view = :ledgers_new, error: nil) = erb(view, locals: { error: error })

      # The page makes the deploy key the first time that it shows it.
      def connect_page(ledger, url: nil, error: nil)
        key = ledger.deploy_key
        Ledger.lock(ledger.id) { LedgerRepo.keygen(key) unless File.exist?(key) }
        erb :ledgers_connect, locals: { ledger: ledger, key: File.read("#{key}.pub").chomp, url: url, error: error }
      end

      # The name of a new ledger, while the person has fewer than MAX_LEDGERS: each ledger
      # holds two threads from boot.
      def ledger_name(view = :ledgers_new)
        name = Ledger.clean_name(params[:name])
        halt 422, new_ledger_page(view, error: 'Falta el nombre del ledger.') if name.empty?
        if Ledger.owned_by(user.id).size >= MAX_LEDGERS
          halt 422, new_ledger_page(view, error: "Ya tienes #{MAX_LEDGERS} ledgers, el máximo.")
        end
        name
      end

      # Another user's ledger and an unknown id get the same 404, so a guess learns nothing.
      def unconnected_ledger
        ledger = Ledger.find(params[:id])
        halt(*LedgerScope.not_found) unless ledger&.owner_id == user.id && !connected?(ledger)
        ledger
      end
    end

    private

    # A failure after the clone removes it, so the person can try again: the connect
    # page is there only while repo/ is not. After the clone of an empty repo there is
    # no origin/main to pull, so this is a plain push, not commit_and_push. The name that
    # the person typed replaces the title of the repo.
    def connect(ledger, url)
      repo = LedgerRepo.clone(url, ledger.repo_dir, key: ledger.deploy_key)
      main = NewLedger.prepare(ledger.repo_dir, title: ledger.name)
      repo.git('push', '-u', 'origin', 'HEAD')
      Ledger.update(ledger.id, main_file: main, remote_url: url)
    rescue LedgerRepo::Error
      FileUtils.rm_rf(ledger.repo_dir)
      raise
    end

    # The person brought their own ledger, so the one from the first sign-in goes, if nobody used it.
    # The connect is done: a bucket that fails only leaves it there, to delete by hand.
    def drop_starter
      Ledger.owned_by(user.id).each do |ledger|
        Ledger.lock(ledger.id) { destroy_ledger(ledger) if NewLedger.untouched?(ledger) }
      end
    rescue S3::Error => e
      Log.puts "✗ No se pudo borrar el ledger vacío: #{e.message}"
    end

    def delete_page(ledger, error: nil)
      erb :delete, locals: { title: "Borrar el ledger #{ledger.name}", ledgers: [ledger], person: nil,
                             word: ledger.name, back: delete_back(ledger), error: error }
    end

    # The page with the delete button: the settings of the ledger, or the list when it has no
    # pages yet, or the owner's page in Usuarios for the admin.
    def delete_back(ledger)
      return person_page(ledger) unless mine?(ledger)

      connected?(ledger) ? "/l/#{ledger.id}/ledger" : '/ledgers'
    end

    def mine?(ledger) = ledger.owner_id == user.id

    def person_page(ledger) = "/admin/users/#{ledger.owner_id}"

    # A ledger of the user, or of anyone for the admin.
    def ledger_to_delete
      ledger = Ledger.find(params[:id])
      halt(*LedgerScope.not_found) unless ledger && (mine?(ledger) || user.admin?)
      ledger
    end
  end
end
