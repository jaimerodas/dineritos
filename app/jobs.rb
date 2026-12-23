# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'securerandom'
require 'stringio'
require 'time'

module Dineritos
  # One queue, one worker thread, an append-only JSONL log. Nothing else.
  class Jobs
    # token is the upload directory's name (see Inbox#add), so a failed job can
    # be retried from the same PDF; a job logged before this field is nil, no retry.
    # uploaded_at is the time of that upload, which keeps the Bandeja's order after the PDF goes.
    Job = Struct.new(:id, :label, :token, :uploaded_at, :status, :started_at, :finished_at, :error, :output,
                     keyword_init: true) do
      def running? = status == 'running'
      def done? = %w[ok failed].include?(status)
      # A job in the queue or running has not ended.
      def ended_before?(time) = done? && Time.iso8601(finished_at) < time
    end

    INTERRUPTED_ERROR = 'interrumpido por un reinicio'

    def initialize(log_path:)
      @log_path = log_path
      @mutex = Mutex.new
      @queue = Queue.new
      @jobs = {}
      load_log
      recover_running_jobs
    end

    def push(label:, token: nil, uploaded_at: nil, &body)
      job = Job.new(id: SecureRandom.hex(8), label: label, token: token, uploaded_at: uploaded_at, status: 'queued')
      @mutex.synchronize { @jobs[job.id] = job }
      log(job)
      @queue.push([job, body])
      job
    end

    def find(id)
      @mutex.synchronize { @jobs[id] }
    end

    def all
      @mutex.synchronize { @jobs.values.reverse }
    end

    # The queued or running job with this label, or nil.
    def pending(label) = all.find { |job| job.label == label && !job.done? }

    def work_one
      job, body = @queue.pop
      run(job, body)
      job
    end

    def start
      @start ||= Thread.new { loop { work_one } }
    end

    private

    def run(job, body)
      job.status = 'running'
      job.started_at = Time.now.utc.iso8601
      log(job)
      job.output = +''
      run_body(job, body)
    ensure
      job.finished_at = Time.now.utc.iso8601
      log(job)
    end

    def run_body(job, body)
      with_log_capture(job) { body.call(job) }
      job.status = 'ok'
    # A plain raise is a message for the person. Any other class is a bug, and its name helps.
    rescue StandardError => e
      job.status = 'failed'
      job.error = e.instance_of?(RuntimeError) ? e.message : "#{e.class}: #{e.message}"
    end

    def with_log_capture(job)
      old_sink = Log.sink
      Log.sink = StringIO.new(job.output)
      yield
    ensure
      Log.sink = old_sink
    end

    def log(job)
      @mutex.synchronize do
        FileUtils.mkdir_p(File.dirname(@log_path))
        File.open(@log_path, 'a') { |f| f.puts(JSON.generate(job.to_h.compact)) }
      end
    end

    def load_log
      return unless File.exist?(@log_path)

      File.foreach(@log_path) do |line|
        attrs = JSON.parse(line, symbolize_names: true)
        @jobs[attrs[:id]] = Job.new(**attrs)
      end
    end

    # A restart empties the in-memory queue, so a queued job is as lost as a running one.
    def recover_running_jobs
      @jobs.each_value do |job|
        next unless job.running? || job.status == 'queued'

        job.status = 'failed'
        job.error = INTERRUPTED_ERROR
        job.finished_at = Time.now.utc.iso8601
        log(job)
      end
    end
  end
end
