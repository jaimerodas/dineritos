# frozen_string_literal: true

module Dineritos
  # Revisar's guesses (Suggestions): after each good job, and from "Sugerir cuentas" for a
  # statement processed before them. The call always runs on the job queue, never in a request,
  # because it can take longer than the proxy waits. Reopens App to keep app.rb a table of contents.
  class App
    SUGGEST_LABEL = 'Sugerencias '

    post '/accounts/:account/:yymm/suggest', PERIOD do
      rules_account!
      account, period = params.values_at(:account, :yymm)
      halt 404, 'No existe ese estado de cuenta' unless File.exist?(Config.statement_path(account, period, 'beancount'))
      extraction_allowed!

      redirect "/jobs/#{self.class.enqueue_suggestions(account, period).id}", 303
    end

    class << self
      def enqueue_suggestions(account, period)
        client = self.client
        ledger = Ledger.current
        jobs.push(label: "#{SUGGEST_LABEL}#{account} #{period}") do
          Ledger.with(ledger) { write_suggestions(client, account, period) }
        end
      end

      # The first categories can come after the statements, whose corridas had nothing to guess from.
      def suggest_after_categories
        return unless client

        Config.accounts.keys.select { |key| rules?(key) }.each do |key|
          periods = Config.statement_periods(key).reject { |period| File.exist?(Suggestions.path(key, period)) }
          periods.each { |period| enqueue_suggestions(key, period) }
        end
      end
    end

    # Job bodies, which run on the job thread, with no request.
    class << self
      def write_suggestions(client, account, period)
        Log.puts "Sugerencias guardadas: #{Suggestions.new(client).write(account, period)}"
      end

      # After a good statement, outside the lock. A failure is a line of the job's log, never a
      # failed job: the statement is already pushed, and the button can ask again.
      def suggest_after_job(client, account, period)
        return unless client && rules?(account)
        return Log.puts('Sin sugerencias: llegaste al límite del mes') if Usage.capped?(Ledger.current.owner_id)

        write_suggestions(client, account, period)
      rescue StandardError => e
        Log.puts "✗ Sin sugerencias: #{e.message}"
      end
    end

    helpers do
      # Revisar's part: the guesses, the corrida that is making them, and the button while
      # there are none, none is coming and the model can be asked. `invoiced` are the rows with
      # a tax document: one of them without a guess also brings the button, because its
      # invoice came after the guesses.
      def suggest_locals(account, period, invoiced)
        label = "#{SUGGEST_LABEL}#{account} #{period}"
        pending = self.class.jobs.pending(label)
        guesses = Suggestions.read(account, period)
        missing = !File.exist?(Suggestions.path(account, period)) ||
                  invoiced.any? { |row| !guesses.key?(Suggestions.key(row)) }
        { guesses: guesses, suggesting: pending, can_suggest: !pending && missing && can_suggest? }
      end

      def can_suggest? = self.class.client && !Usage.capped?(Ledger.current.owner_id)
    end
  end
end
