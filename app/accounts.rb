# frozen_string_literal: true

module Dineritos
  # Accounts list, per-account config, and the per-account PDF history.
  # Reopens App to keep app.rb a table of contents.
  class App
    get '/accounts' do
      erb :accounts, locals: { closed: Config.accounts.select { |_k, c| c['closed'] } }
    end

    # The whole file, for adding an account. The per-account editor below is for the rest.
    get '/accounts/yaml' do
      content = File.exist?(Config.accounts_file) ? File.read(Config.accounts_file) : ''
      render_editor(**yaml_locals(content: content, notice: saved_notice))
    end

    post '/accounts/yaml' do
      content = params[:content].to_s
      validate_accounts_yaml!(content)
      save_config!(Config.accounts_file, content, 'accounts.yaml')
      redirect '/accounts/yaml?saved=1', 303
    rescue EditorError => e
      render_editor(status: 422, **yaml_locals(content: content, error: e.message))
    end

    # A form for one Default-pipeline account. The other pipelines need extra
    # accounts and stay on the whole-file editor.
    get '/accounts/new' do
      values = { 'openai_prompt_type' => 'default', 'opened_on' => Date.today.iso8601 }
      erb :account_new, locals: new_account_locals(values, nil)
    end

    post '/accounts/new' do
      values = NewAccount::FIELDS.to_h { |f| [f, params[f].to_s.strip] }
      key, entry, opened_on = NewAccount.parse!(values)

      Ledger.lock do
        yaml = NewAccount.append_block(File.read(Config.accounts_file), key, entry)
        File.write(Config.accounts_file, yaml)
        NewAccount.add_open_line(Config.account_opens_file, opened_on, entry['beancount_account'])
        commit("cuenta #{key}")
      end
      redirect '/upload', 303
    rescue NewAccount::Invalid => e
      status 422
      erb :account_new, locals: new_account_locals(values, e.message)
    end

    # The form's locals. The datalist offers the accounts the ledger already opens that can
    # receive statements, so an adopted ledger's accounts are picked, not retyped.
    def new_account_locals(values, error)
      { values: values, prompt_types: NewAccount.prompt_types, error: error,
        ledger_accounts: LedgerAccounts.active.grep(/\A(Assets|Liabilities):/) }
    end

    get '/accounts/:key' do
      key = params[:key]
      halt 404, 'Cuenta desconocida' unless Config.accounts.key?(key)

      rows = account_pdf_rows(key)
      erb :account, locals: { key: key, rows: rows, error: nil }
    rescue S3::Error => e
      status 502
      erb :account, locals: { key: key, rows: [], error: e.message }
    end

    # A PDF or the XML of a tax document on disk (LocalPdfs#presigned_url), with the type
    # of its extension. Nothing here when S3 has them.
    get '/pdfs/*' do
      file = LocalPdfs.new(Config.pdfs_dir).path(params['splat'].first)
      halt 404, 'No hay ese archivo' unless file

      send_file file
    end

    get '/accounts/:key/config' do
      key = params[:key]
      halt 404, 'Cuenta desconocida' unless Config.accounts.key?(key)

      block = AccountBlock.extract(File.read(Config.accounts_file), key)
      halt 404, 'Cuenta desconocida' unless block

      render_editor(**account_config_locals(key, content: block, notice: saved_notice))
    end

    post '/accounts/:key/config' do
      key = params[:key]
      halt 404, 'Cuenta desconocida' unless Config.accounts.key?(key)

      content = params[:content].to_s
      data = parse_yaml_hash!(content)
      raise EditorError, "El bloque debe definir solo #{key}" unless data.keys == [key]
      raise EditorError, "#{key}: falta beancount_account" unless account_entry_valid?(data[key])

      # From the read to the push, so a job's cutoff day is not lost in between.
      Ledger.lock do
        text = AccountBlock.replace(File.read(Config.accounts_file), key, content)
        validate_accounts_yaml!(text)
        save_config!(Config.accounts_file, text, "accounts #{key}")
      end
      redirect "/accounts/#{Rack::Utils.escape_path(key)}/config?saved=1", 303
    rescue EditorError => e
      render_editor(status: 422, **account_config_locals(key, content: content, error: e.message))
    end

    helpers do
      def yaml_locals(**extra) = { title: 'accounts.yaml', action: '/accounts/yaml' }.merge(extra)

      def account_config_locals(key, **extra)
        action = "/accounts/#{Rack::Utils.escape_path(key)}/config"
        { title: "Config de #{key}", action: action, account: key, tab: :config }.merge(extra)
      end

      # The PDFs in S3, plus a `missing` row for each expected period with no PDF, so the gaps are visible.
      def account_pdf_rows(key)
        by_period = self.class.s3.list(Config.pdf_prefix(key)).filter_map { |entry| account_pdf_row(key, entry) }.to_h
        periods = by_period.keys | expected_periods(key, by_period.keys)
        periods.sort.reverse.map { |period| by_period[period] || { period: period, missing: true } }
      end

      # Every 'YYMM' from the first PDF to the newest period that has closed. A closed account gets
      # no more statements, so its last PDF is the end. None without a PDF.
      def expected_periods(key, uploaded)
        return [] if uploaded.empty?

        first, newest = uploaded.minmax.map { |period| Date.strptime(period, '%y%m') }
        config = Config.accounts[key]
        last = config['closed'] ? newest : Dashboard.last_closed(config['cutoff_day'])
        (first..last).map { |d| d.strftime('%y%m') }.uniq
      end

      # ['YYMM', row] for a PDF of this account, nil for anything else under the prefix.
      def account_pdf_row(key, entry)
        parsed = AccountConfig.parse_filename(entry[:key])
        return unless parsed && parsed[0] == key

        period = parsed[1]
        [period, { period: period, size: entry[:size], uploaded_at: entry[:last_modified],
                   processed: File.exist?(Config.statement_path(key, period, 'beancount')) }]
      end
    end
  end
end
