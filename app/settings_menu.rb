# frozen_string_literal: true

module Dineritos
  # The menu of Configuración, in place of the menu of the app: the pages of the ledger (App),
  # then the pages of the person and of the admin (Page). It is the same in both, so that they
  # read as one place. "Volver" does not name the ledger: it never changes it.
  module SettingsMenu
    # Name → its page, then the other paths that mark it (the POSTs that answer with that page).
    LEDGER = { 'General' => %w[/ledger], 'Repositorio' => %w[/ledger/repo /ledger/main /ledger/remote],
               'Conexiones' => %w[/tokens] }.freeze
    PERSON = { 'Mi cuenta' => %w[/profile], 'Uso del modelo' => %w[/profile/usage],
               'Ledgers' => %w[/ledgers /] }.freeze
    ADMIN = { 'Usuarios' => %w[/admin] }.freeze

    # `root` is the /l/<id> of `ledger`. Both are nil for a person with no ledger to go back to.
    def settings_menu(ledger, root)
      groups = [['Tu cuenta', settings_entries(PERSON)]]
      groups << ['Administración', settings_entries(ADMIN)] if request.env['dineritos.user']&.admin?
      groups.unshift([nil, [['‹ Volver', "#{root}/", nil, nil]]], ['Ledger', settings_entries(LEDGER, root)]) if ledger
      erb :_menu, layout: false, locals: { ledger: ledger&.name, groups: groups, foot: [] }
    end

    # The longest of `prefixes` that has this page under it, or nil.
    def marked(prefixes)
      path = request.path_info
      prefixes.select { |prefix| path == prefix || path.start_with?("#{prefix}/") }.max_by(&:size)
    end

    private

    def settings_entries(pages, root = nil)
      mark = marked([LEDGER, PERSON, ADMIN].flat_map(&:values).flatten)
      pages.map { |name, paths| [name, "#{root}#{paths.first}", ('page' if paths.include?(mark)), nil] }
    end
  end
end
