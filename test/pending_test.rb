# frozen_string_literal: true

require 'test_helper'

class PendingTest < Minitest::Test
  include TestHelpers

  Pending = Dineritos::Pending

  class Repo
    attr_reader :messages

    def initialize = @messages = []
    def commit(message) = @messages << message
  end

  def setup = enter_test_ledger
  def teardown = leave_test_ledger

  def test_the_mode_is_on_while_the_file_exists
    refute_predicate Pending, :on?
    assert_empty Pending.messages

    Pending.start

    assert_predicate Pending, :on?
    assert_empty Pending.messages

    Pending.stop

    refute_predicate Pending, :on?
  end

  def test_a_message_of_several_lines_comes_back_whole
    Pending.start
    Pending.add("Edición AMEX 2607: 2026-08-01 PASE\n\nAntes:\nuno\n")

    assert_equal ["Edición AMEX 2607: 2026-08-01 PASE\n\nAntes:\nuno\n"], Pending.messages
  end

  def test_one_held_save_keeps_its_message_and_more_give_a_count_and_their_first_lines
    assert_equal "Edición A\n\nAntes:\n", Pending.message(["Edición A\n\nAntes:\n"])
    assert_equal "2 cambios\n\nEdición A\nRevisión B", Pending.message(["Edición A\n\nAntes:\n", 'Revisión B'])
  end

  def test_flush_commits_the_held_saves_and_keeps_the_mode_on
    repo = Repo.new
    Pending.start
    Pending.add('Edición A')
    Pending.add('Edición B')

    Pending.flush(repo)

    assert_equal ["2 cambios\n\nEdición A\nEdición B"], repo.messages
    assert_empty Pending.messages
    assert_predicate Pending, :on?
  end

  def test_flush_commits_nothing_when_nothing_is_held
    repo = Repo.new
    Pending.start

    Pending.flush(repo)
    Pending.stop
    Pending.flush(repo)

    assert_empty repo.messages
  end
end
