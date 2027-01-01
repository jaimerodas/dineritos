# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'securerandom'

module Dineritos
  # The Bandeja: the uploads that wait for a person to confirm them. Each one is a
  # directory under incoming/, named by a random token, with the PDF under its original
  # name and, once the classifier answered, classification.json. All of it is on disk.
  class Inbox
    ANSWER = 'classification.json'
    TOKEN = /\A\h{16}\z/

    Item = Struct.new(:token, :pdf, :answer, :added_at) do
      def filename = File.basename(pdf)
      def account = answer&.[]('account')
      def period = answer&.[]('period')

      # "<account> <period>" when the answer names a known account and a period, else nil.
      def label
        "#{account} #{period}" if Config.accounts.key?(account) && period.to_s.match?(/\A\d{4}\z/)
      end

      # The file name gives the account and the period ("AMEX 2508.pdf"): the person chose them.
      def named? = AccountConfig.parse_filename(pdf) == [account, period]

      # The statement of the answer is in the ledger: a job needs Sobrescribir.
      def exists? = !label.nil? && File.exist?(Config.statement_path(account, period, 'beancount'))
    end

    # status is what the upload needs: :classifying, :error (the classifier failed),
    # :busy (a queued or running job has its label), :failed (its job failed), :unknown,
    # :found (an account that the ledger does not have),
    # :exists, :repeated (another upload has the same label) or :ready. job is the
    # newest job of the upload, or nil.
    Row = Struct.new(:item, :status, :job) do
      # A queued or running job holds the upload: no person can change it until the job ends.
      def held? = job&.done? == false
    end

    def initialize(dir)
      @dir = dir
    end

    # Each upload that no queued or running job holds, oldest first. `jobs` is newest first.
    def rows(jobs)
      rows = with_jobs(jobs).reject(&:held?)
      labels = rows.filter_map { |row| row.item.label }.tally
      busy = jobs.reject(&:done?).filter_map(&:label)
      rows.each { |row| row.status = status(row, labels, busy) }
    end

    # Each upload that a queued or running job holds, oldest first, with that job.
    def held(jobs) = with_jobs(jobs).select(&:held?)

    # A new upload: a copy of `source` under `name`, in a directory of its own.
    # The name comes from the client: Rack keeps only its base name, and so does this.
    def add(source, name)
      token = SecureRandom.hex(8)
      FileUtils.mkdir_p(File.join(@dir, token))
      FileUtils.cp(source, File.join(@dir, token, File.basename(name)))
      find(token)
    end

    # Every upload that still has its PDF, oldest first. Statement deletes the PDF after
    # the extraction, so a job that fails later leaves a directory without one.
    def items
      tokens = Dir.exist?(@dir) ? Dir.children(@dir) : []
      tokens.filter_map { |token| find(token) }.sort_by(&:added_at)
    end

    # The upload of `token`, or nil. The token check keeps a request inside incoming/.
    def find(token)
      return unless token.to_s.match?(TOKEN)

      dir = File.join(@dir, token)
      pdfs = Dir.children(dir).grep(/\.pdf\z/i)
      return unless pdfs.size == 1

      pdf = File.join(dir, pdfs.first)
      answer = File.join(dir, ANSWER)
      Item.new(token, pdf, File.exist?(answer) ? JSON.parse(File.read(answer)) : nil, File.mtime(pdf))
    rescue SystemCallError # no such upload, or a job removed it during the read
      nil
    end

    # Through a rename, so a page never reads half an answer.
    def record(token, answer) = write(token, answer) { |tmp, path| File.rename(tmp, path) }

    # The classifier's answer, unless the person chose first: a link fails where a rename
    # would replace. Truthy when it wrote.
    def record_first(token, answer)
      write(token, answer) do |tmp, path|
        File.link(tmp, path)
      rescue Errno::EEXIST
        nil
      ensure
        File.delete(tmp)
      end
    end

    def discard(token)
      FileUtils.rm_rf(File.join(@dir, token))
    end

    # The answer goes, so the upload is classifying again.
    def forget(token) = FileUtils.rm_f(File.join(@dir, token, ANSWER))

    private

    def with_jobs(jobs) = items.map { |item| Row.new(item, nil, jobs.find { |job| job.token == item.token }) }

    # Each write has its own temporary file, because a request and the worker can write at once.
    def write(token, answer)
      path = File.join(@dir, token, ANSWER)
      tmp = "#{path}.#{SecureRandom.hex(4)}"
      File.write(tmp, JSON.generate(answer))
      yield tmp, path
    end

    # First where the upload is in the process, then what its answer says. :busy comes before
    # :failed and the answer: a second job of the label would fail with "ya existe".
    def status(row, labels, busy)
      return :classifying unless row.item.answer
      return :error if row.item.answer['error']
      return :busy if busy.include?(row.item.label)
      return :failed if row.job&.status == 'failed'

      answer_status(row.item, labels)
    end

    def answer_status(item, labels)
      return FoundAccount.of(item.answer).known? && item.period ? :found : :unknown unless item.label
      return :exists if item.exists?

      labels[item.label] > 1 ? :repeated : :ready
    end

    # One thread that classifies new uploads in order. It is not the job worker, so an
    # extraction never holds up the Bandeja. The queue is in memory, so a new worker
    # takes back every upload without an answer: a restart loses nothing. `after` gets
    # the token once the answer is saved. A person can choose (Llenar a mano) before the
    # worker's turn, or while the model answers: the choice wins both times.
    class Worker
      def initialize(inbox, after: nil, &classify)
        @inbox = inbox
        @after = after
        @classify = classify
        @queue = Queue.new
        inbox.items.reject(&:answer).each { |item| push(item.token) }
      end

      def push(token) = @queue.push(token)

      def start
        @start ||= Thread.new { loop { work_one } }
      end

      def work_one = work(@queue.pop)

      # One upload, now. Public, so a request can answer a "<Key> YYMM.pdf" without the queue.
      def work(token)
        item = @inbox.find(token)
        return token if item.nil? || item.answer

        @after&.call(token) if @inbox.record_first(token, twin_answer(item) || answer(item.pdf))
        token
      rescue SystemCallError # discarded, or processed, while the model answered
        token
      end

      private

      def answer(pdf)
        @classify.call(pdf)
      rescue StandardError => e
        { error: e.message }
      end

      # The answer of another upload of the same file, so the second costs no model call. The
      # two then show as repetido. 'waits' goes: it is the reason of the other upload. A name
      # like "<Key> YYMM.pdf" is the person's choice, and free: classify reads it. This thread
      # has no ledger to tell a known key, so any such name skips the twin.
      def twin_answer(item)
        return if AccountConfig.parse_filename(item.pdf)

        @inbox.items.find { |other| twin?(other, item) }&.answer&.except('waits')
      end

      # Another upload with a good answer and the same bytes. compare_file checks the size first.
      def twin?(other, item)
        other.token != item.token && other.answer && !other.answer['error'] &&
          FileUtils.compare_file(other.pdf, item.pdf)
      rescue SystemCallError # a job removed one of the PDFs
        false
      end
    end
  end
end
