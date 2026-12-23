# frozen_string_literal: true

require 'test_helper'
require 'fileutils'

class InboxTest < Minitest::Test
  include TestHelpers

  def setup
    @dir = Dir.mktmpdir
    @source = File.join(@dir, 'source.pdf')
    File.write(@source, "%PDF-1.4\n")
    @inbox = Dineritos::Inbox.new(File.join(@dir, 'incoming'))
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  # A PDF with other bytes than @source.
  def other_pdf = File.join(@dir, 'other.pdf').tap { |path| File.write(path, "%PDF-1.4\n%otro\n") }

  def test_add_keeps_the_original_name_in_a_directory_of_its_own
    item = @inbox.add(@source, 'Estado de cuenta.pdf')

    assert_match(/\A\h{16}\z/, item.token)
    assert_equal 'Estado de cuenta.pdf', item.filename
    assert File.exist?(item.pdf)
    assert_nil item.answer
  end

  # Rack already keeps only the base name of an upload; a name with a path that comes
  # another way stays inside its directory too.
  def test_a_name_with_a_path_stays_in_its_directory
    item = @inbox.add(@source, '../../otro/x.pdf')

    assert_equal 'x.pdf', item.filename
    assert_equal File.join(@dir, 'incoming', item.token, 'x.pdf'), item.pdf
  end

  def test_a_recorded_answer_comes_back_with_the_item
    item = @inbox.add(@source, 'a.pdf')

    @inbox.record(item.token, account: 'AMEX', period: '2608')

    assert_equal({ 'account' => 'AMEX', 'period' => '2608' }, @inbox.find(item.token).answer)
    assert_equal ['a.pdf', 'classification.json'], Dir.children(File.dirname(item.pdf)).sort
  end

  def test_items_are_the_uploads_with_a_pdf_oldest_first
    first = @inbox.add(@source, 'a.pdf')
    second = @inbox.add(@source, 'b.pdf')
    File.utime(Time.now - 60, Time.now - 60, first.pdf)
    File.utime(Time.now, Time.now, second.pdf)
    gone = @inbox.add(@source, 'c.pdf')
    File.delete(gone.pdf) # Statement deletes the PDF after the extraction

    assert_equal [first.token, second.token], @inbox.items.map(&:token)
  end

  def test_items_of_a_missing_directory_are_none
    assert_empty @inbox.items
  end

  def test_find_refuses_a_token_that_could_leave_the_directory
    @inbox.add(@source, 'a.pdf')

    assert_nil @inbox.find('../incoming')
    assert_nil @inbox.find('0' * 16)
  end

  def test_discard_removes_the_upload
    item = @inbox.add(@source, 'a.pdf')

    @inbox.discard(item.token)

    assert_nil @inbox.find(item.token)
  end

  def test_the_worker_records_the_answer_of_each_pushed_upload
    item = @inbox.add(@source, 'a.pdf')
    worker = Dineritos::Inbox::Worker.new(@inbox) { |pdf| { account: 'AMEX', period: File.basename(pdf, '.pdf') } }

    worker.push(item.token)
    worker.work_one

    assert_equal({ 'account' => 'AMEX', 'period' => 'a' }, @inbox.find(item.token).answer)
  end

  def test_an_error_becomes_the_answer_and_the_worker_goes_on
    bad = @inbox.add(@source, 'bad.pdf')
    good = @inbox.add(@source, 'good.pdf')
    worker = Dineritos::Inbox::Worker.new(@inbox) do |pdf|
      raise Dineritos::LLM::RateLimitError.new('rate limited', status: 429) if pdf.end_with?('bad.pdf')

      { account: 'AMEX' }
    end

    worker.push(bad.token)
    worker.push(good.token)
    worker.work_one
    worker.work_one

    assert_equal({ 'error' => 'rate limited' }, @inbox.find(bad.token).answer)
    assert_equal({ 'account' => 'AMEX' }, @inbox.find(good.token).answer)
  end

  def test_an_upload_discarded_before_its_turn_is_skipped
    item = @inbox.add(@source, 'a.pdf')
    calls = 0
    worker = Dineritos::Inbox::Worker.new(@inbox) { calls += 1 }

    worker.push(item.token)
    @inbox.discard(item.token)
    worker.work_one

    assert_equal 0, calls
    refute Dir.exist?(File.dirname(item.pdf))
  end

  # The job removes the directory when it ends well; the answer then has nowhere to go.
  def test_an_upload_removed_while_the_model_answers_does_not_stop_the_worker
    item = @inbox.add(@source, 'a.pdf')
    worker = Dineritos::Inbox::Worker.new(@inbox) do
      @inbox.discard(item.token)
      { account: 'AMEX' }
    end

    worker.push(item.token)

    assert_equal item.token, worker.work_one
    refute Dir.exist?(File.dirname(item.pdf))
  end

  # Llenar a mano while the model reads the PDF: the late answer must not replace the choice,
  # and nothing runs after it.
  def test_a_late_answer_keeps_the_choice_of_the_person
    item = @inbox.add(@source, 'a.pdf')
    after = []
    worker = Dineritos::Inbox::Worker.new(@inbox, after: ->(token) { after << token }) do
      @inbox.record(item.token, account: 'AMEX', period: '2608')
      { account: 'BBVA', period: '2607' }
    end

    worker.work_one

    assert_equal({ 'account' => 'AMEX', 'period' => '2608' }, @inbox.find(item.token).answer)
    assert_empty after
    assert_equal ['a.pdf', 'classification.json'], Dir.children(File.dirname(item.pdf)).sort
  end

  # The person filled it in before the worker got to it: no model call.
  def test_an_upload_answered_before_its_turn_costs_no_call
    item = @inbox.add(@source, 'a.pdf')
    calls = 0
    worker = Dineritos::Inbox::Worker.new(@inbox) { calls += 1 }
    @inbox.record(item.token, account: 'AMEX', period: '2608')

    worker.work_one

    assert_equal 0, calls
  end

  # A request answers a "<Key> YYMM.pdf" at once, and does not wait behind the queue.
  def test_work_answers_one_upload_now
    after = []
    worker = Dineritos::Inbox::Worker.new(@inbox, after: ->(token) { after << token }) { { account: 'AMEX' } }
    item = @inbox.add(@source, 'a.pdf') # after the worker, so its queue is empty

    assert_equal item.token, worker.work(item.token)
    assert_equal({ 'account' => 'AMEX' }, @inbox.find(item.token).answer)
    assert_equal [item.token], after
  end

  # The same PDF twice: the second takes the answer of the first, and costs no model call.
  def test_a_twin_of_an_answered_upload_takes_its_answer_without_a_call
    first = @inbox.add(@source, 'a.pdf')
    @inbox.record(first.token, 'account' => 'AMEX', 'period' => '2608', 'waits' => 'no es el siguiente')
    calls = 0
    worker = Dineritos::Inbox::Worker.new(@inbox) { calls += 1 }
    twin = @inbox.add(@source, 'b.pdf')

    worker.work(twin.token)

    assert_equal 0, calls
    assert_equal({ 'account' => 'AMEX', 'period' => '2608' }, @inbox.find(twin.token).answer)
  end

  # The person renamed the file to correct a wrong guess: the name wins, and it costs no call anyway.
  def test_a_named_twin_keeps_the_answer_of_its_name
    first = @inbox.add(@source, 'a.pdf')
    @inbox.record(first.token, 'account' => 'AMEX', 'period' => '2608')
    worker = Dineritos::Inbox::Worker.new(@inbox) { { account: 'BBVA', period: '2607' } } # as Classifier reads the name
    named = @inbox.add(@source, 'BBVA 2607.pdf')

    worker.work(named.token)

    assert_equal({ 'account' => 'BBVA', 'period' => '2607' }, @inbox.find(named.token).answer)
  end

  def test_a_different_file_still_asks_the_model
    first = @inbox.add(@source, 'a.pdf')
    @inbox.record(first.token, 'account' => 'AMEX')
    worker = Dineritos::Inbox::Worker.new(@inbox) { { account: 'BBVA' } }
    item = @inbox.add(other_pdf, 'b.pdf')

    worker.work(item.token)

    assert_equal({ 'account' => 'BBVA' }, @inbox.find(item.token).answer)
  end

  # --- the status of a row ------------------------------------------------

  def with_zeus
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'config', 'accounts.yaml'), "Zeus:\n  beancount_account: Liabilities:Zeus\n")
      yield
    end
  end

  def add_zeus(name)
    @inbox.add(@source, name).tap { |item| @inbox.record(item.token, 'account' => 'Zeus', 'period' => '2612') }
  end

  def job(status, token) = Dineritos::Jobs::Job.new(id: SecureRandom.hex(8), label: 'Zeus 2612', token:, status:)

  def statuses(jobs) = @inbox.rows(jobs).map { |row| [row.item.token, row.status] }

  # Procesar there would start a second job, which fails with "ya existe".
  def test_a_twin_of_the_upload_of_a_running_job_is_busy
    with_zeus do
      running = add_zeus('a.pdf')
      twin = add_zeus('b.pdf')

      assert_equal [[twin.token, :busy]], statuses([job('running', running.token)])
    end
  end

  def test_a_label_with_only_done_jobs_keeps_its_status
    with_zeus do
      item = add_zeus('a.pdf')

      assert_equal [[item.token, :ready]], statuses([job('ok', 'f' * 16), job('failed', 'e' * 16)])
    end
  end

  # The pending job's upload left the Bandeja: Statement deleted its PDF.
  def test_a_failed_row_with_a_pending_job_of_its_label_is_busy
    with_zeus do
      item = add_zeus('a.pdf')

      assert_equal [[item.token, :busy]], statuses([job('queued', 'f' * 16), job('failed', item.token)])
    end
  end

  # The queue is in memory: after a restart, the worker takes back the uploads without an answer.
  def test_a_new_worker_queues_every_upload_without_an_answer
    waiting = @inbox.add(@source, 'a.pdf')
    answered = @inbox.add(other_pdf, 'b.pdf') # another file: a twin would take its answer
    @inbox.record(answered.token, account: 'AMEX')
    seen = []
    worker = Dineritos::Inbox::Worker.new(@inbox) do |pdf|
      seen << pdf
      { account: 'BBVA' }
    end

    worker.work_one

    assert_equal [waiting.pdf], seen
    assert_equal({ 'account' => 'AMEX' }, @inbox.find(answered.token).answer)
  end
end
