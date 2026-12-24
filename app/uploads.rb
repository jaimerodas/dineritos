# frozen_string_literal: true

require 'fileutils'
require 'date'

module Dineritos
  # Upload PDFs, from the web form or the iOS Shortcut. They wait in the Bandeja (Inbox),
  # where a thread classifies them, until a person confirms them and a job runs.
  class App
    # The Bandeja's word and glyph for each status. ▲ needs a person; ■ failed. A ready upload
    # still waits for a click: "listo" means done on Recientes.
    INBOX_STATUS = { classifying: %w[running clasificando], ready: ['missing', 'por confirmar'],
                     error: ['failed', 'no se clasificó'], failed: %w[failed falló],
                     unknown: ['missing', 'sin identificar'], exists: ['missing', 'ya existe'],
                     repeated: %w[missing repetido], busy: %w[missing repetido] }.freeze

    # The days after the cutoff day that a statement can still close on its own. Measured
    # on 68 statements: 66 closed on the day, and 2 the day after. Never the day before: a
    # statement that closes on the 31st, read as an account that closes on the 1st, would pass.
    CUTOFF_SLACK = 0..1

    # Each finished row reads its statement, so the page shows these many, and the rest on demand.
    PREVIOUS = 25

    # No account, no upload: the classifier would spend a model call and the
    # Bandeja could not name an account.
    before '/upload*' do
      redirect '/accounts/new', 303 if Config.accounts.empty?
    end

    get '/upload' do
      erb :upload, locals: { error: nil }
    end

    # One or more PDFs. The answer does not wait for the model: the Bandeja shows each
    # PDF as the classifier gets to it. A refusal is the form again, with what went wrong.
    post '/upload' do
      pdfs = uploaded_pdfs
      halt 422, erb(:upload, locals: { error: upload_refusal }) unless pdfs

      add_to_inbox(pdfs)
      redirect '/inbox', 303
    end

    # The share sheet's way in (an iOS Shortcut); Login checks the token. Every answer is
    # JSON, the errors too: a Shortcut reads a body more easily than a status.
    post '/api/upload' do
      api_scope 'upload'
      content_type :json
      halt 422, JSON.generate(error: 'Primero da de alta una cuenta') if Config.accounts.empty?
      pdfs = uploaded_pdfs
      halt 422, JSON.generate(error: 'Sube un PDF') unless pdfs

      add_to_inbox(pdfs)
      status 202
      # /api/ has no ledger prefix, so the link names the token's ledger itself. From APP_URL,
      # never the request's Host header, as the sign-in links.
      JSON.generate(inbox: "#{ENV.fetch('APP_URL')}/l/#{Ledger.current.id}/inbox")
    end

    # After "Guardar solo el PDF" or Descartar, the redirect names what went, so the row does not
    # vanish without a word. A label must name an account and a period.
    get '/inbox' do
      account, _, period = (saved = params[:guardado].to_s).rpartition(' ')
      saved = nil unless Config.accounts.key?(account) && period.match?(/\A\d{4}\z/)
      inbox_page(saved: saved, discarded: params[:descartado])
    end

    # The PDF of an upload, for the frame of its sheet.
    get '/inbox/:token/pdf' do
      item = self.class.inbox.find(params[:token]) || halt(404)
      send_file item.pdf, type: 'application/pdf', disposition: 'inline'
    end

    # One route for each way to process: `tokens` lists the uploads. A sheet sends its own
    # account[token] and period[token]; a button on a row and "Procesar los listos" send none,
    # so the classifier's answer goes. Each comes back to the Bandeja, which follows the corrida.
    post '/inbox/process' do
      refusal = extraction_refusal
      refuse refusal if refusal
      choices = params[:tokens].to_s.split.uniq.map { |token| inbox_choice(token) }
      refuse 'Nada que procesar.' if choices.empty?

      choices.each { |choice| self.class.enqueue_inbox(*choice) }
      redirect '/inbox', 303
    end

    # Only the PDF: no model, no ledger, no job. The put takes seconds, so it runs in the
    # request. The upload goes once the bucket has the PDF.
    post '/inbox/backup' do
      item, account, period = inbox_choice(params[:token])
      self.class.s3.put(Config.pdf_key(account, period), item.pdf)
      FileUtils.rm_rf(File.dirname(item.pdf))
      redirect "/inbox?#{URI.encode_www_form(guardado: "#{account} #{period}")}", 303
    rescue S3::Error => e
      refuse "No se pudo guardar el PDF: #{e.message}", 502
    end

    # The classifier failed (a model error, no key, the cap): its answer goes, and the worker
    # asks again. Only then: another call for an answer that did not fail costs the same.
    post '/inbox/classify' do
      item = waiting_item!(params[:token])
      refuse "#{item.filename} ya está clasificado." unless item.answer&.key?('error')

      self.class.inbox.forget(item.token)
      self.class.inbox_worker.push(item.token)
      redirect '/inbox', 303
    end

    post '/inbox/discard' do
      item = waiting_item!(params[:token])
      self.class.inbox.discard(item.token)
      redirect "/inbox?#{URI.encode_www_form(descartado: item.filename)}", 303
    end

    private

    def inbox_page(error: nil, sheet: nil, saved: nil, discarded: nil)
      list, previous = inbox_lists(self.class.jobs.all)
      erb :inbox, locals: { list: list, previous: previous, error: error, sheet: sheet, saved: saved,
                            discarded: discarded }
    end

    # The Bandeja again, with why an action was refused, instead of a bare page. A sheet sends its
    # own fields, so that sheet opens again with them and the message.
    def refuse(message, status = 422)
      sheet = params[:account].keys.first if params[:account].is_a?(Hash)
      halt status, inbox_page(error: message, sheet: sheet)
    end

    # Why the upload saved nothing, for the form.
    def upload_refusal
      others = [params[:pdf]].flatten.compact.map { |file| upload_name(file) }.reject(&:empty?).grep_v(/\.pdf\z/i)
      return 'Elige al menos un PDF.' if others.empty?

      "No se subió nada: #{others.join(', ')} #{others.size > 1 ? 'no son' : 'no es'} PDF."
    end

    # [[the temp file, the original name], …] of the uploaded files, or nil unless there
    # is at least one and each one is a PDF. The web form sends pdf[], the Shortcut pdf.
    def uploaded_pdfs
      files = [params[:pdf]].flatten.compact
      names = files.map { |file| upload_name(file) }
      return if names.empty? || !names.all? { |name| name.match?(/\.pdf\z/i) }

      files.map { |file| file[:tempfile].path }.zip(names)
    end

    # Each PDF in a directory of its own, under its original name, which is what lets
    # Classifier's filename shortcut fire. A named file needs no model, so it is answered (and
    # maybe processed) now; the classifier thread takes any other, behind the model calls.
    def add_to_inbox(pdfs)
      worker = self.class.inbox_worker
      pdfs.each do |source, name|
        token = self.class.inbox.add(source, name).token
        key, = AccountConfig.parse_filename(name)
        Config.accounts.key?(key) ? worker.work(token) : worker.push(token)
      end
    end

    # Rack leaves a plain multipart filename as BINARY; browsers send it as UTF-8.
    def upload_name(file)
      return '' unless file.is_a?(Hash)

      file[:filename].to_s.dup.force_encoding(Encoding::UTF_8).scrub
    end

    # The upload of `token` while it waits for a person. A stale page or a second tab can name one
    # that a job holds: changing it then would race the job.
    def waiting_item!(token)
      item = self.class.inbox.find(token) || refuse('Esa subida ya no está pendiente.')
      return item unless self.class.jobs.all.any? { |job| job.token == item.token && !job.done? }

      refuse "#{item.filename} ya está en una corrida."
    end

    def inbox_rows = self.class.inbox.rows(self.class.jobs.all)

    # [Pendientes, Anteriores], each with the newest upload first: the uploads that wait or that a
    # corrida holds, then each statement with its newest corrida (a Row with no item). A corrida
    # that runs on after its PDF is gone is still in the first.
    def inbox_lists(jobs)
      inbox = self.class.inbox
      done, running = left_inbox(jobs).partition { |row| row.job.done? }
      [inbox.rows(jobs) + inbox.held(jobs) + running, done].map do |rows|
        rows.sort_by { |row| upload_order(row) }.reverse
      end
    end

    # The time of the upload, to the second, and its token for the uploads of one second. A job
    # logged before uploaded_at has its end instead: the boot ended every such job.
    def upload_order(row)
      return [row.item.added_at.to_i, row.item.token] if row.item

      [Time.iso8601(row.job.uploaded_at || row.job.finished_at).to_i, row.job.token.to_s]
    end

    # The newest job of each statement whose upload left the Bandeja. By upload first, because the
    # person can correct the statement of one that failed. The PDF goes after the extraction, but
    # the job still commits and makes Revisar's guesses. A failed job that kept its PDF is a
    # waiting row instead. A corrida of guesses has no upload.
    def left_inbox(jobs)
      statements = jobs.reject { |job| job.label.start_with?(SUGGEST_LABEL) }
      newest = statements.uniq { |job| job.token || job.id }.uniq(&:label)
      newest.reject { |job| self.class.inbox.find(job.token) }.map { |job| Inbox::Row.new(nil, nil, job) }
    end

    # [item, account, period, overwrite] of one Bandeja row, or the Bandeja with why not. Without
    # fields, the answer.
    def inbox_choice(token)
      item = waiting_item!(token)
      account = row_param(:account, token) || item.account
      period = row_param(:period, token) || item.period
      refuse 'Elige una cuenta de la lista.' unless Config.accounts.key?(account)
      refuse 'El periodo va como AAMM: 2607 es julio de 2026.' unless period.to_s.match?(/\A\d{4}\z/)
      overwrite = row_param(:overwrite, token) == '1'
      writable!(account, period, overwrite)

      [item, account, period, overwrite]
    end

    # Procesar and "Guardar solo el PDF" both write the statement's PDF: not while a job writes it,
    # and not over a statement that exists without Sobrescribir.
    def writable!(account, period, overwrite)
      label = "#{account} #{period}"
      refuse "Ya hay una corrida de #{label_name(label)}: espera a que termine." if self.class.jobs.pending(label)
      return if overwrite || !File.exist?(Config.statement_path(account, period, 'beancount'))

      refuse "#{label_name(label)} ya existe: marca Sobrescribir."
    end

    def row_param(name, token) = params[name].is_a?(Hash) ? params[name][token] : nil

    # From a request (Procesar, Reintentar) and from the Bandeja's thread (auto_process).
    class << self
      # The choice becomes the answer, so a row whose job fails comes back as the person
      # left it. The printed period end, when there is one, fills in the cutoff day.
      def enqueue_inbox(item, account, period, overwrite)
        answer = (item.answer || {}).except('error', 'waits').merge('account' => account, 'period' => period)
        inbox.record(item.token, answer)
        period_end = iso_date(answer['period_end'])
        enqueue_statement(account: account, period: period, pdf_path: item.pdf, overwrite: overwrite) do
          AccountConfig.record_cutoff(account, period_end) if period_end
        end
      end

      # The collaborators are read here rather than inside the block: the block runs on
      # the worker thread, which has no ledger of its own.
      def enqueue_statement(account:, period:, pdf_path:, overwrite:, &after)
        statement = Statement.new(pdf_path, client: client, s3: s3, account: account, period: period,
                                            overwrite: overwrite)
        run_job(account, period, statement, pdf_path, &after)
      end

      # Procesar without the click, once the classifier's answer is saved. A ready upload
      # that auto_hold keeps, or whose step fails, waits in the Bandeja with the reason.
      def auto_process(token)
        item = ready(token)
        return unless item

        reason = auto_hold(item)
        reason ? wait(item, reason) : enqueue_inbox(item, item.account, item.period, false)
      rescue StandardError => e
        wait(item, e.message) if item
      end

      private

      # The upload of `token` while the Bandeja calls it ready and there is a model to extract it.
      def ready(token)
        inbox.rows(jobs.all).find { |row| row.item.token == token && row.status == :ready }&.item if client
      end

      def wait(item, reason) = inbox.record(item.token, item.answer.merge('waits' => reason))

      # Why a ready upload waits for a person, or nil: it goes on its own only when it is
      # the statement that the dashboard expects next, or when the person named the file.
      def auto_hold(item)
        return 'llegaste al límite del mes' if Usage.capped?(Ledger.current.owner_id)

        off_schedule(item.account, item.period, item.answer['period_end']) unless item.named?
      end

      # Why a statement is not the one that the dashboard expects next, or nil.
      def off_schedule(account, period, period_end)
        day = Config.accounts[account]['cutoff_day']
        return 'la cuenta aún no tiene día de corte' unless day

        closing = Dashboard.last_closing(day)
        expected = (closing - 15).strftime('%y%m')
        return "el último periodo cerrado es #{expected}" unless period == expected

        printed = iso_date(period_end)
        "cerró el #{period_end} y su corte es el día #{day}" unless printed && CUTOFF_SLACK.cover?(printed - closing)
      end

      # The printed period end is optional: the filename shortcut has none.
      def iso_date(value)
        Date.iso8601(value.to_s)
      rescue Date::Error
        nil
      end

      # Pull before the work and push after it, so the statement is written on top of
      # the latest ledger; a job that fails leaves the upload where it is, for a retry.
      # The block runs after a good statement and rides on the same commit. The worker
      # thread has no ledger of its own, so the body takes the caller's. The pull holds
      # the ledger's lock, and so do the writes with the block and the commit; the model
      # calls between them and after them (Revisar's guesses) do not.
      def run_job(account, period, statement, pdf_path, &after)
        repo = self.repo
        client = self.client
        ledger = Ledger.current
        label = "#{account} #{period}"
        jobs.push(label: label, **upload_of(pdf_path)) do
          Ledger.with(ledger) do
            process_statement(repo, statement, label, File.dirname(pdf_path), after)
            suggest_after_job(client, account, period)
          end
        end
      end

      # The upload's directory name, and its time, which keeps the Bandeja's order after the PDF goes.
      def upload_of(pdf_path)
        { token: File.basename(File.dirname(pdf_path)), uploaded_at: File.mtime(pdf_path).utc.iso8601 }
      end

      def process_statement(repo, statement, label, upload_dir, after)
        pull(repo)
        status = statement.process do
          after&.call
          DollarRates.update
          repo.commit_and_push(label)
        end
        raise statement.failure unless status == Statement::OK

        FileUtils.rm_rf(upload_dir)
      end
    end
  end
end
