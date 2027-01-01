# frozen_string_literal: true

require 'json'
require 'fileutils'

module Dineritos
  # One PDF's lifecycle: extract, save, detail, convert, merge, clean up. The job
  # knows the account and the period from the Bandeja, where a person confirmed them.
  class Statement
    NO_ACCOUNT_CONFIG = :no_account_config
    OVERWRITE_DECLINED = :overwrite_declined
    OK = :ok
    ERROR = :error

    # Why process did not end OK, for the person: the job fails with it.
    attr_reader :failure

    def initialize(pdf_path, client:, s3:, account:, period:, period_end: nil, overwrite: false)
      @pdf_path = pdf_path
      @client = client
      @s3 = s3
      @account_name = account
      @date_str = period
      @period_end = period_end
      @overwrite = overwrite
    end

    # The account can be gone by the time the job runs: its first step is a pull.
    # The block runs after a good statement, in the same Ledger.lock as its writes: the
    # job commits there.
    def process(&)
      @account_config = Config.accounts[@account_name]
      return stop(NO_ACCOUNT_CONFIG, "La cuenta #{@account_name} ya no está en accounts.yaml") unless @account_config

      Log.puts "== Processing: #{File.basename(@pdf_path)}"
      Log.puts "Account: #{@account_name}"
      return stop(OVERWRITE_DECLINED, "#{@account_name} #{@date_str} ya existe: marca Sobrescribir") if blocked?

      run_pipeline(&)
    end

    private

    def stop(status, reason)
      Log.puts "✗ #{reason}"
      @failure = reason
      status
    end

    def output_paths
      @output_paths ||= %i[beancount json].to_h { |ext| [ext, Config.statement_path(@account_name, @date_str, ext)] }
    end

    # There is no terminal to ask, so the caller decides with overwrite:.
    def blocked?
      existing = output_paths.values.select { |path| File.exist?(path) }
      return false if @overwrite || existing.empty?

      Log.puts '! Existing files, not overwriting:'
      existing.each do |path|
        Log.puts "  #{Log.short_path(path)} (modified #{File.mtime(path).strftime('%Y-%m-%d %H:%M')})"
      end
      true
    end

    # The order is the point. S3 has the PDF before we pay for an extraction, and the
    # local copy outlives everything that can fail, so a failed job leaves a retry
    # sitting on disk instead of nothing at all. The put and the model call take
    # minutes, so only the writes and the block hold the lock. An error there raises,
    # past the rescues, so the job fails with it.
    def run_pipeline
      pipeline = Pipeline.for(@account_config)
      back_up_pdf
      transactions = extract_transactions(pipeline)
      pipeline.validate!(transactions)
      discard_local_pdf
      Log.puts pipeline.summary(transactions)
    rescue *LLM::HANDLED => e
      @failure = LLM.report(e)
      ERROR
    rescue StandardError => e
      stop(ERROR, e.message)
    else
      Ledger.lock do
        # The cutoff day comes first, because the balance needs it.
        pipeline = Pipeline.for(AccountConfig.with_cutoff(@account_name, @period_end) || @account_config)
        save_json(transactions)
        run_detailer if pipeline.runs_detailer?
        convert_to_beancount(pipeline)
        merge_into_ledger
        yield if block_given?
      end
      OK
    end

    def back_up_pdf
      key = Config.pdf_key(@account_name, @date_str)
      @s3.put(key, @pdf_path)
      Log.puts "Saved PDF: #{key}"
    end

    def discard_local_pdf
      File.delete(@pdf_path)
      Log.puts 'Deleted local PDF'
    end

    def extract_transactions(pipeline)
      spec = pipeline.request_spec(Config.prompt_spec(@account_config['openai_prompt_type'] || 'default'))
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      transactions = @client.extract(@pdf_path, spec)
      Log.puts "Extracted transactions (#{(Process.clock_gettime(Process::CLOCK_MONOTONIC) - start).round}s)"
      transactions
    end

    def save_json(transactions)
      FileUtils.mkdir_p(File.dirname(output_paths[:json]))
      File.write(output_paths[:json], JSON.pretty_generate(transactions))
      Log.puts "Saved JSON: #{Log.short_path(output_paths[:json])}"
    end

    def run_detailer
      yaml_path = Config.rules_path(@account_name)

      if yaml_path && File.exist?(yaml_path)
        Log.detailer_stats(Detailer.new(output_paths[:json], yaml_path).run)
      else
        Log.puts 'ℹ No detailer config found, skipping enrichment'
      end
    end

    def convert_to_beancount(pipeline)
      pipeline.convert(json_path: output_paths[:json], output: output_paths[:beancount])
      Log.puts "Saved Beancount: #{Log.short_path(output_paths[:beancount])}"
    end

    def merge_into_ledger
      BeancountMerger.merge(output_paths[:beancount])
      Log.puts "Merged into: #{Log.short_path(Config.main_file)}"
    end
  end
end
