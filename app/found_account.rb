# frozen_string_literal: true

module Dineritos
  # "Esto encontramos": a PDF of an account that the ledger does not have. The person confirms what
  # the classifier read, and that opens the account and processes its PDFs. Reopens App.
  class App
    # It waits for the whole upload, because one confirmation answers for each PDF of the account.
    # shortcut: one PDF after another, a few seconds each; classify them at once if that gets slow.
    get '/inbox/:token/account' do
      item = self.class.inbox.find(params[:token])
      redirect '/inbox' if item.nil? || item.label || item.answer&.key?('error')

      found_page(item, { 'period' => item.period, **found_fields(FoundAccount.of(item.answer)) })
    end

    post '/inbox/:token/account' do
      item = waiting_item!(params[:token])
      refusal = extraction_refusal
      refuse refusal if refusal
      values = %w[issuer kind name suggested period existing].to_h { |field| [field, params[field].to_s.strip] }
      unless values['period'].match?(/\A\d\d(0[1-9]|1[0-2])\z/)
        raise NewAccount::Invalid, 'El periodo va como AAMM: 2607 es julio de 2026'
      end

      self.class.enqueue_found(item, found_account!(item, values), values['period'])
      redirect after_found, 303
    rescue NewAccount::Invalid => e
      status 422
      found_page(item, values, error: e.message)
    end

    helpers do
      def found_page(item, values, error: nil)
        reading = self.class.inbox.items.count { |other| other.answer.nil? }
        erb :found_account, locals: { item: item, found: FoundAccount.of(item.answer), values: values,
                                      reading: reading, error: error }
      end

      def found_fields(found)
        name = found.name if found.known?
        { 'issuer' => found.issuer, 'kind' => found.kind, 'name' => name }
      end

      # The key of the account: the one that the person picked, or a new one.
      def found_account!(item, values)
        existing = values['existing']
        return open_found_account(item, values) if existing.empty?
        raise NewAccount::Invalid, 'Elige una cuenta de la lista' unless Config.accounts.key?(existing)

        writable!(existing, values['period'], false)
        existing
      end

      def open_found_account(item, values)
        found = FoundAccount.of(item.answer.to_h.merge(values.slice('issuer', 'kind')))
        raise NewAccount::Invalid, 'Falta el banco o el tipo de cuenta' unless found.known?

        # A name that nobody changed follows a corrected bank or type.
        name = values['name'] unless values['name'] == values['suggested']
        Ledger.lock { open_new_account(*NewAccount.parse!(found.values(name, values['period']))) }
      end
    end

    helpers do
      # Two names can make one Beancount account, whose movements would mix.
      def open_new_account(key, entry, opened_on)
        free = LedgerAccounts.openable?(entry['beancount_account'])
        raise NewAccount::Invalid, 'Ya hay una cuenta con ese nombre' unless free

        open_account(key, entry, opened_on)
      end

      # Inside the ledger's lock, from NewAccount.parse! on: a second click finds the key taken.
      def open_account(key, entry, opened_on)
        yaml = File.exist?(Config.accounts_file) ? File.read(Config.accounts_file) : ''
        File.write(Config.accounts_file, NewAccount.append_block(yaml, key, entry))
        NewAccount.add_open_line(Config.account_opens_file, opened_on, entry['beancount_account'])
        commit("cuenta #{key}")
        key
      end

      # The next PDF with an account to confirm, then the categories of a new ledger.
      def after_found
        found = self.class.inbox_items(:found).first
        return "/inbox/#{found.token}/account" if found

        Categories.missing? ? '/categories' : '/inbox'
      end

      # '1 nov al 30 nov 2026', as the PDF prints it.
      def printed_period(answer)
        first, last = answer.values_at('period_start', 'period_end').map { |date| Date.iso8601(date.to_s) }
        "#{short_day(first)} al #{short_day(last)} #{last.year}"
      rescue Date::Error
        nil
      end
    end

    class << self
      # Processes the upload as a statement of `account`, and the others of the same account with it.
      def enqueue_found(item, account, period)
        others = claim_same(item, account)
        enqueue_inbox(item, account, period, false)
        ready = inbox_items(:ready).select { |other| others.include?(other.token) }
        ready.each { |other| enqueue_inbox(other, account, other.period, false) }
      end

      # The uploads that wait with `status`.
      def inbox_items(status) = inbox.rows(jobs.all).select { |row| row.status == status }.map(&:item)

      private

      # Gives `account` to the other uploads of the account of `item`. Their tokens.
      def claim_same(item, account)
        found = FoundAccount.of(item.answer)
        others = inbox_items(:found).select { |other| found.same?(FoundAccount.of(other.answer)) } - [item]
        others.each { |other| inbox.record(other.token, other.answer.merge('account' => account)) }.map(&:token)
      end
    end
  end
end
