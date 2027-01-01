# frozen_string_literal: true

module Dineritos
  # The categories of a new ledger, once: a list to edit, and one commit. After it, Revisar opens
  # any other. Reopens App.
  class App
    # The empty fields under each list, to add a category.
    SPARE_CATEGORIES = 3

    get '/categories' do
      redirect '/' unless Categories.missing?

      values = Categories::STARTER.transform_values do |names|
        (names + ([''] * SPARE_CATEGORIES)).map { |name| { 'name' => name, 'on' => '1' } }
      end
      erb :categories, locals: { values: values, error: nil }
    end

    post '/categories' do
      values = category_values
      Ledger.lock do
        redirect '/', 303 unless Categories.missing? # a second click, after the first one saved
        picked_accounts(values).each { |name| NewAccount.add_open_line(Config.account_opens_file, Categories::OPENED_ON, name) }
        commit('Categorías')
      end
      self.class.suggest_after_categories unless Usage.capped?(Ledger.current.owner_id)
      redirect Config.accounts.empty? ? '/upload' : '/inbox', 303
    rescue EditorError => e
      status 422
      erb :categories, locals: { values: values, error: e.message }
    end

    helpers do
      # A ledger that skipped the page, or the person's own repo without any. The first PDF comes before
      # them. No alert, so the menu does not count it.
      def categories_lines
        Config.accounts.any? && Categories.missing? ? [['pending', 'Faltan tus categorías', nil, '/categories']] : []
      end

      # {kind => [{'name' =>, 'on' =>}]} from the form, whatever it sends.
      def category_values
        Categories::STARTER.keys.to_h do |kind|
          rows = params['category'].is_a?(Hash) ? params['category'][kind] : nil
          [kind, rows.is_a?(Hash) ? rows.values.grep(Hash) : []]
        end
      end

      def picked_accounts(values)
        accounts = values.flat_map do |kind, rows|
          rows.select { |row| row['on'] }.map { |row| row['name'].to_s.strip }.reject(&:empty?)
              .map { |name| category_account(kind, name) }
        end
        raise EditorError, 'Elige por lo menos una categoría.' if accounts.empty?

        accounts.uniq
      end

      def category_account(kind, name)
        account = Categories.account(kind, name)
        return account if LedgerAccounts.openable?(account)

        raise EditorError, "«#{name}» no puede ser una categoría: empieza con una letra."
      end
    end
  end
end
