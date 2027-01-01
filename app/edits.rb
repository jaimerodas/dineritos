# frozen_string_literal: true

module Dineritos
  # The edit dialog of one transaction (Campos and the text) and the editor of a whole file.
  # Reopens App to keep reports.rb the reports.
  class App
    helpers do
      # `file` and `line` are checked by LedgerEdit itself: the trust boundary for both.
      def ledger_edit
        LedgerEdit.new(file: params[:file], line: params[:line], checker: self.class.reports)
      end

      # The text that a save writes: the Beancount tab's `content`, or Campos's fields on the original,
      # with the parts that "Dividir" takes out of a posting, and the amounts in another currency.
      def edited_text
        return params[:content] if params.key?('content')

        accounts, splits, foreign =
          params.values_at(:account, :split, :foreign).map { |sent| sent.is_a?(Hash) ? sent : {} }
        TransactionFields.apply(params[:original], payee: params[:payee], narration: params[:narration],
                                                   accounts: accounts, splits: splits, foreign: foreign)
      end
    end

    helpers do
      # "Abrir la cuenta y guardar": each of `opens`, [account, the date of its first posting], gets
      # its `open` line while the block saves, and a save that raises leaves that file as it was.
      # Under the ledger's lock.
      def opening(opens)
        return yield if opens.empty?

        path = Config.account_opens_file
        before = File.read(path)
        opens.each { |account, date| NewAccount.add_open_line(path, NewAccount.open_date(account, date), account) }
        begin
          yield
        rescue StandardError
          File.write(path, before)
          raise
        end
      end

      # The accounts that the form asked to open, `open[]`: every one that the person approved so
      # far, because a save with two new accounts takes two clicks.
      def asked_to_open = Array(params[:open]).grep(String).uniq

      # What the edit dialog asked to open, for `opening`: each account that LedgerAccounts.openable?
      # takes and that the transaction, as edited, posts to. None for a whole file, which has no one date.
      def edit_opening(edited)
        return [] unless params[:line].to_i.positive?

        date = Date.iso8601(edited[0, 10])
        asked_to_open.select { |account| edited.match?(/^[ \t]+#{Regexp.escape(account)}(?:\s|\z)/) }
                     .select { |account| LedgerAccounts.openable?(account) }.map { |account| [account, date] }
      rescue Date::Error
        []
      end
    end

    helpers do
      # Campos of a transaction, its description cut where the statement page cuts it; nil off one.
      # `statement` is LedgerEdit#statement.
      def edit_fields(text, statement)
        fields = TransactionFields.of(text)
        fields&.merge(description: split_description(fields[:description]),
                      postings: whole_source(fields[:postings], Config.accounts[statement&.first]))
      end

      # In a statement, the posting on the statement's own account cannot be divided: it is the
      # amount of the row, as the PDF has it. So it loses the `amount` that offers "Dividir".
      def whole_source(postings, config)
        return postings unless config

        source, = StatementRows.split(postings, [config['beancount_account'], *(config['accounts'] || {}).values])
        postings.map { |posting| posting.equal?(source) ? posting.except(:amount, :currency) : posting }
      end

      # The main file and every file it includes outside accounts/, whose files the statement
      # pages already open, relative to the ledger as /files/ takes them. A file that nothing
      # includes is left out, and so is every file of a ledger that LedgerFiles refuses: the
      # page of errors says why.
      def other_ledger_files
        LedgerFiles.all.map { |file| Reports.ledger_file(file) }.reject { |file| file.start_with?('accounts/') }
      rescue LedgerFiles::Unsafe
        []
      end
    end

    # One transaction as text, by file and line, or the whole file without a
    # line: {first, last, text, errors, fields}, the errors that start inside it,
    # and Campos when the block is a transaction that the dialog can rewrite.
    get '/edit' do
      edit = ledger_edit
      block = edit.block
      fields = edit_fields(block[:text], edit.statement) if params[:line].to_i.positive?
      content_type :json
      JSON.generate(block.merge(errors: errors_in(params[:file], block[:first], block[:last]), fields: fields).compact)
    rescue LedgerEdit::NotFound
      halt 404, 'No existe esa transacción'
    end

    # The save writes the block, checks the whole ledger, and commits and pushes (or, in
    # "Varios cambios", holds the commit).
    # A failed check is 422 with the errors as JSON, so the editor can mark the
    # lines; every other failure is plain text. The file is back as it was on
    # 422, and saved but only committed locally on 502. The lock keeps a job and a pull
    # out from the first check to the push.
    post '/edit' do
      Ledger.lock do
        edit = ledger_edit
        edited = edited_text.to_s
        text = opening(edit_opening(edited)) { edit.save(original: params[:original], edited: edited) }
        commit(edit.commit_message(original: params[:original], edited: text))
      end
      status 204
    rescue LedgerEdit::NotFound
      halt 404, 'No existe esa transacción'
    rescue LedgerEdit::Stale
      halt 409, 'El archivo cambió en el ledger. Cancela y vuelve a abrirlo.'
    rescue LedgerEdit::Invalid => e
      content_type :json
      halt 422, JSON.generate(errors: e.errors)
    rescue Beancount::Transaction::SplitError => e
      content_type :json
      halt 422, JSON.generate(errors: [e.message])
    rescue Reports::Error => e
      halt 502, "No se pudo validar el ledger: #{e.message}"
    rescue LedgerRepo::Error => e
      halt 502, "Guardado en el servidor, pero no se pudo subir: #{e.message}"
    end

    get '/files' do
      erb :files
    end

    # The editor page of any `.beancount` file of the ledger, where an error of
    # another file sends the person. The path checks are LedgerEdit's.
    get '/files/*' do
      file = params[:splat].first
      edit = LedgerEdit.new(file: file, line: nil, checker: self.class.reports)
      erb :file, locals: { file: file, text: edit.block[:text], statement: edit.statement,
                           notice: ('Guardado' if params[:saved]) }
    rescue LedgerEdit::NotFound
      halt 404, 'No existe ese archivo'
    end
  end
end
