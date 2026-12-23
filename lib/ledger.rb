# frozen_string_literal: true

require 'fileutils'
require 'monitor'
require 'securerandom'
require 'time'

module Dineritos
  # There is no current ledger on this thread. A request outside a ledger, or a thread
  # that forgot Ledger.with, gets this instead of another ledger's data.
  class NoLedger < StandardError; end

  # One ledger: `repo_dir` is its git clone, `dir` holds the rest (the job log, the
  # uploads, the PDFs without a bucket, the deploy key). The rows are in DB; `from_row`
  # puts both directories under DATA_DIR, and a test can point them anywhere.
  Ledger = Data.define(:id, :owner_id, :name, :main_file, :pdf_prefix, :dir, :repo_dir, :rfc) do
    # `rfc` is the RFC of the person whose tax documents the ledger takes (see Cfdis). A
    # ledger that a test makes by hand has none.
    def initialize(rfc: nil, **rest) = super

    @locks = {}
    @locks_mutex = Mutex.new

    # One lock per ledger, around git and the writes to its files: a job's pull and its
    # writes, an editor save, a pull, a report's check of the includes and its rledger run.
    # Never around a model call, which can take minutes. A Monitor, so a locked block can
    # call code that locks again.
    def self.lock(id = current.id, &)
      @locks_mutex.synchronize { @locks[id] ||= Monitor.new }.synchronize(&)
    end

    def self.all = DB.execute('SELECT * FROM ledgers ORDER BY created_at, id').map { |row| from_row(row) }

    def self.owned_by(user_id)
      DB.execute('SELECT * FROM ledgers WHERE owner_id = ? ORDER BY created_at, id', user_id)
        .map { |row| from_row(row) }
    end

    def self.find(id)
      row = DB.first('SELECT * FROM ledgers WHERE id = ?', id)
      row && from_row(row)
    end

    def self.from_row(row)
      dir = File.join(Config.data_dir, 'ledgers', row['id'])
      new(id: row['id'], owner_id: row['owner_id'], name: row['name'], main_file: row['main_file'],
          pdf_prefix: row['pdf_prefix'], dir: dir, repo_dir: File.join(dir, 'repo'), rfc: row['rfc'])
    end

    # 8 characters from [a-z0-9]. The primary key refuses a repeat, which 36^8 makes rare.
    def self.new_id = SecureRandom.alphanumeric(8, chars: [*'a'..'z', *'0'..'9'])

    # The row and the directory. The caller makes repo/ with NewLedger.prepare or
    # LedgerRepo.clone.
    def self.create(owner_id:, name:)
      id = new_id
      DB.execute('INSERT INTO ledgers (id, owner_id, name, main_file, pdf_prefix, created_at) ' \
                 "VALUES (?, ?, ?, 'main.beancount', ?, ?)", id, owner_id, name, own_prefix(id),
                 Time.now.utc.iso8601)
      find(id).tap { |ledger| FileUtils.mkdir_p(ledger.dir) }
    end

    # The first name of the app. It stays: a rename would move every PDF and XML.
    def self.own_prefix(id) = "frijolero/ledgers/#{id}"

    # A name from a form, in one line: it also goes into the main file as `option "title"`,
    # where a line break would start a directive.
    def self.clean_name(text) = text.to_s.gsub(/(?:[[:space:]]|[[:cntrl:]])+/, ' ').strip

    # The PDFs under its prefix belong to this ledger alone. Not so for the adopted ledger:
    # its prefix, frijolero, holds every other ledger and the backups.
    def own_pdfs? = pdf_prefix == Ledger.own_prefix(id)

    # Its PDFs and the XML of its tax documents (an S3 or a LocalPdfs), then its directory
    # (the clone, the job log, the uploads and the deploy key), then its rows. The bucket goes first because it is the
    # step that can fail: the row stays until the rest is gone, so the delete can run again.
    # Its usage rows stay: the cap of the month counts them.
    def self.destroy(ledger, pdfs)
      raise ArgumentError, "El ledger #{ledger.id} comparte sus PDF con otros: se borra a mano" unless ledger.own_pdfs?

      lock(ledger.id) do
        pdfs.delete_prefix("#{ledger.pdf_prefix}/")
        FileUtils.rm_rf(ledger.dir)
        DB.transaction do
          DB.execute('DELETE FROM api_tokens WHERE ledger_id = ?', ledger.id)
          DB.execute('DELETE FROM cfdis WHERE ledger_id = ?', ledger.id) # its lines go with it
          DB.execute('DELETE FROM ledgers WHERE id = ?', ledger.id)
        end
      end
    end

    # The column names come from this list, never from the caller.
    def self.update(id, **fields)
      unknown = fields.keys - %i[name main_file remote_url rfc]
      raise ArgumentError, "Ledger.update no cambia #{unknown.join(', ')}" if unknown.any?

      check(fields)
      DB.execute("UPDATE ledgers SET #{fields.keys.map { |key| "#{key} = ?" }.join(', ')} WHERE id = ?",
                 *fields.values, id)
    end

    # The app appends to the main file, so it must be a .beancount in the root: a path out
    # of the ledger would write to another one. An RFC has 12 characters for a company and
    # 13 for a person.
    def self.check(fields)
      main, rfc = fields.values_at(:main_file, :rfc)
      if main && !(File.basename(main) == main && main.end_with?('.beancount'))
        raise ArgumentError, "El archivo principal es un .beancount en la raíz del ledger, no #{main}"
      end
      raise ArgumentError, "#{rfc} no es un RFC" if rfc && !rfc.match?(/\A[A-ZÑ&]{3,4}\d{6}[A-Z0-9]{3}\z/)
    end
    private_class_method :check

    def deploy_key = File.join(dir, 'deploy_key')

    # The ledger of this request or job. Thread.current[] is fiber-local and nothing
    # inherits it. Fiber[] storage would be inherited by a thread that a request starts.
    def self.current = Thread.current[:dineritos_ledger] || raise(NoLedger, 'No hay un ledger en curso')

    def self.current=(ledger)
      Thread.current[:dineritos_ledger] = ledger
    end

    # Runs the block with `ledger` as the current ledger, and puts the previous one back.
    def self.with(ledger)
      before = Thread.current[:dineritos_ledger]
      self.current = ledger
      yield
    ensure
      self.current = before
    end
  end
end
