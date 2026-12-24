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
      'Documentos' => { 'Cuentas' => %w[/accounts], 'Subidas' => %w[/inbox /upload /jobs],
                        'Archivos' => %w[/files /accounts/yaml] }
    }.freeze
    SETTINGS = %w[/ledger /tokens].freeze

    # The pages with the period of the reports.
    REPORTS = %w[/reports/income /reports/balance /journal].freeze

    helpers do
      def menu
        foot = menu_ledgers << menu_entry('Configuración', SETTINGS)
        locals = { name: Ledger.current.name, groups: menu_groups, foot: foot }
        erb(:_menu, layout: false, locals: locals) + erb(:_pending, layout: false)
      end
    end

    helpers do
      # The first row of a page: its name, its views ([name, href, current]) and what goes at the
      # right, as HTML.
      def title(name, tabs: [], aside: nil)
        links = tabs.map do |label, href, current|
          %(<a href="#{h(ledger_path(href))}"#{' aria-current="true"' if current}>#{h(label)}</a>)
        end
        nav = %(<nav class="tabs" aria-label="Vista">#{links.join}</nav>) if links.any?
        %(<div class="title"><h1>#{h(name)}</h1>#{nav}#{aside}</div>)
      end
    end

    helpers do
      # The page and the menu read the same statuses, once for each request.
      def dashboard
        @dashboard ||= begin
          # jobs.all is newest first, so uniq keeps the newest job of each label: a retry hides the failure.
          jobs = self.class.jobs.all.uniq(&:label).to_h { |job| [job.label, job] }
          Dashboard.new(jobs: jobs, errors: ledger_errors, uploads: inbox_rows)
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
        { 'Dashboard' => dashboard.to_do, 'Subidas' => dashboard.uploads.size }
      rescue StandardError => e
        warn "El menú va sin cuentas de pendientes: #{e.class}: #{e.message}"
        {}
      end
    end

    helpers do
      # [name, href, current, count] of a page of the ledger.
      def menu_entry(name, paths, count = nil)
        [name, ledger_path(paths.first) + menu_query(paths.first), ('page' if paths.include?(menu_mark)), count]
      end

      # The longest prefix wins: /accounts/yaml is of Archivos, not of Cuentas.
      def menu_mark
        path = request.path_info
        prefixes = MENU.values.flat_map(&:values).flatten + SETTINGS
        prefixes.select { |prefix| path == prefix || path.start_with?("#{prefix}/") }.max_by(&:size)
      end

      # From a report to another, the menu keeps the period and the currency, and the sort between
      # the two that sort alike.
      def menu_query(path)
        return '' unless [path, request.path_info].all? { |page| REPORTS.include?(page) }

        sort = sort_param(page_sort) unless [path, request.path_info].include?('/journal')
        query = [query_param(:period), ('mxn=0' unless mxn?), sort].compact.join('&')
        query.empty? ? '' : "?#{query}"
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
