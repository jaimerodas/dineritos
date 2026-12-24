# frozen_string_literal: true

module Dineritos
  # The menu of each page of a ledger (_menu.erb): a panel at the left on a computer, which
  # shrinks to a thin bar, and a drawer on a phone. Reopens App.
  class App < Sinatra::Base
    # Group → name → its page, then the prefixes of the other pages that mark it.
    MENU = {
      nil => { 'Dashboard' => %w[/], 'Errores' => %w[/errors] },
      'Finanzas' => { 'Estado de resultados' => %w[/reports/income],
                      'Balance general' => %w[/reports/balance /patrimonio], 'Diario' => %w[/journal],
                      'Facturas' => %w[/facturas] },
      'Documentos' => { 'Cuentas' => %w[/accounts /files], 'Subidas' => %w[/inbox /upload /jobs] }
    }.freeze

    helpers do
      def menu
        foot = menu_ledgers << menu_entry('Configuración', %w[/ledger /tokens])
        locals = { name: Ledger.current.name, groups: menu_groups, foot: foot }
        erb(:_menu, layout: false, locals: locals) + erb(:_pending, layout: false)
      end
    end

    helpers do
      # Recientes and the menu read the same statuses, once for each request.
      def dashboard
        @dashboard ||= begin
          # jobs.all is newest first, so uniq keeps the newest job of each label: a retry hides the failure.
          jobs = self.class.jobs.all.uniq(&:label).to_h { |job| [job.label, job] }
          Dashboard.new(jobs: jobs, errors: ledger_errors)
        end
      end
    end

    helpers do
      private

      # Errores is there only while there are errors.
      def menu_groups
        counts = { 'Errores' => ledger_errors&.size, **waiting_counts }
        MENU.map do |group, pages|
          pages = pages.except('Errores') unless counts['Errores']&.positive?
          [group, pages.map { |name, paths| menu_entry(name, paths, counts[name]) }]
        end
      end

      # Without counts when an account or a statement is broken: the menu is also on the page
      # that repairs it.
      def waiting_counts
        { 'Dashboard' => dashboard.to_do, 'Subidas' => inbox_rows.size }
      rescue StandardError => e
        warn "El menú va sin cuentas de pendientes: #{e.class}: #{e.message}"
        {}
      end
    end

    helpers do
      # [name, href, current, count] of a page of the ledger.
      def menu_entry(name, paths, count = nil)
        path = request.path_info
        current = 'page' if paths.any? { |prefix| path == prefix || path.start_with?("#{prefix}/") }
        [name, ledger_path(paths.first), current, count]
      end

      # The switch between two ledgers or more. An own repo that is not connected yet has no
      # pages, so its link finishes it.
      def menu_ledgers
        user = request.env['dineritos.user'] # Login's; a test that calls App directly has none
        ledgers = user ? Ledger.owned_by(user.id) : []
        return [] if ledgers.size < 2

        ledgers.map do |ledger|
          id = ledger.id
          href = File.directory?(ledger.repo_dir) ? "/l/#{id}/" : "/ledgers/#{id}/connect"
          [ledger.name, href, ('true' if id == Ledger.current.id), nil]
        end
      end
    end
  end
end
