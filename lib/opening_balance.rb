# frozen_string_literal: true

require 'date'

module Dineritos
  # The balance that a new account starts with: the one that its oldest PDF starts from, or what
  # that PDF says at the close minus the movements when it prints none. One marked transaction for
  # each account, next to its `open`. An older statement moves both back. An account that had
  # postings or statements before this existed has no mark, and nothing here touches it.
  class OpeningBalance
    EQUITY = 'Equity:Saldos-iniciales'

    include Converters::Amounts

    # After the files of `period` are written, in the ledger's lock.
    def self.write(key, period, config)
      files = LedgerFiles.all
      accounts = [config['beancount_account'], *config['accounts']&.values].uniq
      accounts.each { |account| new(files, key, config, account).update(period) }
    rescue LedgerFiles::Unsafe => e
      Log.puts "No opening balance: #{e.message}"
    end

    def initialize(files, key, config, account)
      @files = files
      @key = key
      @config = config
      @account = account
      @name = Regexp.escape(account)
      # With the key, because a reissued card can be a new key on the same account.
      @mark = "; Saldo inicial de #{account}, según el estado de cuenta más viejo de #{key} (docs/ledger.md)"
    end

    def update(period)
      return unless marked? || first?(period)

      read_statements
      return unless @periods.include?(period)

      date = [first_day, *@rows.map(&:first)].min
      open_by(date)
      put(date, opening) if opening
    end

    private

    def opening = @opening || (@closing && (@closing - @rows.sum(&:last)))

    def marked? = @files.any? { |file| File.read(file).include?(@mark) }

    # The first statement of an account that nothing else posts to.
    def first?(period)
      return false unless Config.statement_periods(@key) == [period]

      own = File.realpath(Config.statement_path(@key, period, 'beancount'))
      posting = /^(?:[ \t]+(?:[*!][ \t]+)?|\d{4}-\d{2}-\d{2}[ \t]+pad[ \t]+)#{@name}(?=\s|$)/
      (@files - [own]).none? { |file| File.read(file).match?(posting) }
    end

    # From the oldest statement to the first one that prints a balance. The opening depends on
    # these and on no later one. Only the oldest one's own opening is the account's.
    def read_statements
      @periods = []
      @rows = []
      Config.statement_periods(@key).each do |period|
        data = StatementBalance.json(@key, period) || {}
        @opening = StatementBalance.openings(data, @config).to_h[@account] if @periods.empty?
        @periods << period
        @rows.concat(rows(data))
        @closing = StatementBalance.closings(data, @config).to_h[@account]
        break if @closing || @opening
      end
    end

    # [date, amount] of each row that moves the account.
    def rows(data)
      Array(data['transactions']).filter_map do |row|
        amount = StatementBalance.effects(row, @config)[@account]
        [Date.parse(row['date']), amount] if amount
      end
    end

    # The first day of the oldest statement: the one after the close before it.
    def first_day
      before = (Date.strptime(@periods.first, '%y%m') << 1).strftime('%y%m')
      AccountConfig.closing(before, @config['cutoff_day']) + 1
    end

    # The `open` of the account, on `date` at the latest.
    def open_by(date)
      line = /^\d{4}-\d{2}-\d{2}(?=[ \t]+open[ \t]+#{@name}(?:\s|$))/
      file = file_with(line)
      replace(file, line) { |opened| [opened, date.iso8601].min } if file
    end

    def put(date, amount)
      path = Config.account_opens_file
      NewAccount.add_open_line(path, Date.new(2000, 1, 1), EQUITY) unless LedgerAccounts.active.include?(EQUITY)
      entry = "#{date.iso8601} * \"Saldo inicial\"\n  #{@account}  #{money(amount)} MXN\n  #{EQUITY}\n"
      old = /^#{Regexp.escape(@mark)}\n.*\n(?:[ \t]+\S.*\n?)*/
      file = file_with(old)
      file ? replace(file, old) { "#{@mark}\n#{entry}" } : File.write(path, "\n#{@mark}\n#{entry}\n", mode: 'a')
      Log.puts "Opening balance: #{date.iso8601} #{@account}  #{money(amount)} MXN"
    end

    def file_with(pattern) = @files.find { |file| File.read(file).match?(pattern) }
    def replace(file, pattern, &) = File.write(file, File.read(file).sub(pattern, &))
  end
end
