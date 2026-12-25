# frozen_string_literal: true

module Dineritos
  # The Resumen of Balance general: what the person has and owes, month by month. Each level is
  # its own page, so the back button closes it. Reopens App.
  class App
    class << self
      # [dates, one Reports.worth per date].
      # shortcut: one query per month, about 10 s for the ten years of NetWorth.dates; then keep the closed months.
      def net_worth(today) = kept(:months, today) { net_worth_months(today) }

      private

      # The answer of the block, kept for each ledger until a file that rledger reads changes or
      # the day does: a query takes 85 ms on the droplet.
      def kept(name, today)
        key = [reports, files_stamp, Ledger.current.main_file, today]
        cache = (@kept ||= {})
        place = [Config.ledger_dir, name]
        entry = cache[place]
        entry = cache[place] = [key, yield] unless entry&.first == key
        entry.last
      end

      # LedgerFiles also refuses an unsafe ledger here, before an old answer could show.
      def files_stamp
        LedgerFiles.all.map { |file| [file, File.mtime(file)] }
      rescue LedgerFiles::Unsafe => e
        raise Reports::Error, e.message
      end

      def net_worth_months(today)
        first = reports.first_date
        return [[], []] unless first

        dates = NetWorth.dates(first, today)
        [dates, dates.map { |date| reports.worth(date) }]
      end
    end

    helpers do
      def level_href(slug, account = nil)
        ledger_path("/patrimonio/#{slug}#{"?account=#{Rack::Utils.escape(account)}" if account}")
      end

      # A band with one account opens its journal, and any other opens the next level.
      def band_href(band, slug)
        return level_href(slug || band.key, slug && band.key) unless band.accounts.one?

        ledger_path("/journal?account=#{Rack::Utils.escape(band.accounts.first)}&period=all")
      end

      # [name, href] of each level, from the first to this one.
      def worth_crumbs(slug, root)
        crumbs = [['Resumen', ledger_path('/patrimonio')]]
        return crumbs unless slug

        name, top = NetWorth::GROUPS[slug]
        steps = root.delete_prefix(top).split(':').drop(1)
        crumbs << [name, level_href(slug)]
        crumbs + steps.each_index.map { |i| [steps[i], level_href(slug, [top, *steps[..i]].join(':'))] }
      end

      # "dic 2026", as charts.js writes a month.
      def short_month(date) = "#{Period::MONTHS[date.month - 1][0, 3]} #{date.year}"
    end

    helpers do
      # What `charts.js` draws, or nil with fewer than two dates or nothing to draw.
      def worth_chart(dates, worth)
        return if dates.size < 2 || worth.bands.empty?

        bands = worth.bands.map do |band|
          { key: band.key, name: band.name, href: band_href(band, worth.slug), values: band.values.map(&:to_f) }
        end
        { chart: 'worth', dates: dates, bands: bands, picked: picked_month(dates) }
      end

      # The place in `dates` of the last day of `?period=`: the first month for one before it, and
      # today with none.
      def picked_month(dates)
        last_day = report_period(dates.first, dates.last).to
        dates.index { |date| date >= last_day } || (dates.size - 1)
      end
    end

    # `account` opens a level only when the ledger has it in that group; it never reaches a query.
    get '/patrimonio(/:group)?' do
      slug = params[:group]
      halt 404 unless slug.nil? || NetWorth::GROUPS.key?(slug)

      dates, snapshots = self.class.net_worth(Date.today)
      worth = NetWorth.new(snapshots, slug, (params[:account] if slug))
      halt 404 if slug && worth.accounts.empty?

      erb :net_worth, locals: { worth: worth, error: nil, empty: dates.empty?, chart: worth_chart(dates, worth) }
    rescue Reports::Error => e
      status 502
      erb :net_worth, locals: { worth: NetWorth.new([]), error: e.message, empty: false, chart: nil }
    end
  end
end
