# frozen_string_literal: true

require 'date'

module Dineritos
  # Decides which account a statement PDF belongs to and which period it covers.
  class Classifier
    UNKNOWN = 'unknown'
    # The file name did not answer and there is no client to ask.
    class NoClient < StandardError; end
    # The last three say what account it is when the ledger has none for it (FoundAccount).
    Result = Struct.new(:account, :period, :period_start, :period_end, :issuer, :kind, :last_digits,
                        keyword_init: true) do
      def unknown? = account == UNKNOWN
    end

    def initialize(client:, today: Date.today)
      @client = client
      @today = today
    end

    def classify(pdf_path)
      filename_result(pdf_path) || classify_via_llm(pdf_path)
    end

    private

    # A parseable, known filename ("AMEX 2508.pdf") answers without any model call.
    def filename_result(pdf_path)
      key, period = AccountConfig.parse_filename(pdf_path)
      return nil unless key && Config.accounts[key]

      Result.new(account: key, period: period)
    end

    def classify_via_llm(pdf_path)
      raise NoClient unless @client

      data = @client.extract(pdf_path, request_spec)
      account, period = validate(data)
      Result.new(account: account, period: period,
                 **data.slice('period_start', 'period_end', 'issuer', 'kind', 'last_digits').transform_keys(&:to_sym))
    end

    # The template, read fresh on each call, with the account enum and the
    # instructions' account list filled from accounts.yaml.
    def request_spec
      spec = Config.prompt_spec('classify')
      descriptions = AccountConfig.descriptions
      spec['format']['schema']['properties']['account']['enum'] = descriptions.keys + [UNKNOWN]
      spec['instructions'] += "#{descriptions.map { |key, desc| "- #{key}: #{desc}" }.join("\n")}\n"
      spec
    end

    def validate(data)
      account = data['account']
      description = AccountConfig.descriptions[account]
      account = UNKNOWN if description.nil? || FoundAccount.of(data).other_than?(description)
      start, finish = dates(data)
      return [UNKNOWN, nil] unless plausible?(start, finish)

      [account, period(start, finish)]
    end

    def dates(data)
      [Date.iso8601(data['period_start']), Date.iso8601(data['period_end'])]
    rescue ArgumentError, TypeError
      nil
    end

    def plausible?(start, finish)
      start && finish > start && finish <= @today && finish >= (@today << 24)
    end

    # The month that holds most of the statement's days, so an AMEX cycle of Aug 4
    # to Sep 3 is 2608. The midpoint lands in that month; a tie goes to the start.
    def period(start, finish)
      (start + ((finish - start) / 2).floor).strftime('%y%m')
    end
  end
end
