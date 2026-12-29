# frozen_string_literal: true

require_relative 'settings_menu'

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

    # The pages with the period of the reports.
    REPORTS = %w[/reports/income /reports/balance /patrimonio /journal].freeze
    # The first view of each report, by the path of its table.
    SUMMARIES = { '/reports/income' => '/reports/income?chart=sankey', '/reports/balance' => '/patrimonio' }.freeze

    helpers SettingsMenu
    helpers do
      def menu
        settings = marked(SettingsMenu::LEDGER.values.flatten)
        bar = settings ? settings_menu(Ledger.current, request.script_name) : app_menu
        bar + erb(:_pending, layout: false)
      end

      def app_menu
        foot = menu_ledgers << ['Configuración', ledger_path('/ledger'), nil, nil]
        erb :_menu, layout: false, locals: { ledger: Ledger.current.name, groups: menu_groups, foot: foot }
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
        [name, ledger_path(menu_path(paths.first)), ('page' if paths.include?(menu_mark)), count]
      end

      # The longest prefix wins: /accounts/yaml is of Archivos, not of Cuentas.
      def menu_mark = marked(MENU.values.flat_map(&:values).flatten)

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

    helpers do
      # A report opens its Resumen, and from the table of one report, the table of the other.
      def menu_path(path)
        view = (SUMMARIES[path] unless table?) || path
        with_query(view, *(menu_query(view) if [path, menu_mark].all? { |page| REPORTS.include?(page) }))
      end

      # From a report to another, the menu keeps the period, and the currency and the sort where they apply.
      def menu_query(view)
        mxn = 'mxn=0' unless mxn? || SUMMARIES.value?(view)
        sort = sort_param(page_sort) if table? && view != '/journal'
        [query_param(:period), mxn, sort]
      end

      # `path`, which may have a query, with more `key=value` parts. A nil part is left out.
      def with_query(path, *parts)
        parts.compact.reduce(path) { |url, part| "#{url}#{url.include?('?') ? '&' : '?'}#{part}" }
      end

      # The pull button returns to the view it sits on, with the outcome. Nothing else is honoured.
      def pulled(outcome)
        back = params[:back] if [*REPORTS, *SUMMARIES.values].include?(params[:back])
        with_query(back || SUMMARIES['/reports/income'], "pull=#{Rack::Utils.escape(outcome)}")
      end
    end
  end
end
