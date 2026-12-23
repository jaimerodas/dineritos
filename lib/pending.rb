# frozen_string_literal: true

require 'fileutils'
require 'json'

module Dineritos
  # "Varios cambios": while its file exists, a save of a person writes and checks the ledger,
  # and does not commit. The queue is the uncommitted files of the clone, so every page shows
  # the held saves. The file has the commit message of each one, a JSON string per line.
  # Every call is under the ledger's lock.
  module Pending
    module_function

    def on? = File.exist?(Config.pending_file)
    def start = FileUtils.touch(Config.pending_file)
    def stop = FileUtils.rm_f(Config.pending_file)
    def add(message) = File.write(Config.pending_file, "#{JSON.generate(message)}\n", mode: 'a')

    # ponytail: one line for each save, so a save that changed nothing, or a second save of
    # one transaction, counts too. A fingerprint of the tree for each line if the count matters.
    def messages
      File.readlines(Config.pending_file, chomp: true).map { |line| JSON.parse(line) }
    rescue Errno::ENOENT
      []
    end

    # One held save keeps its own message. More give a count, then the first line of each.
    def message(held)
      held.one? ? held.first : "#{held.size} cambios\n\n#{held.map { |text| text.lines.first.chomp }.join("\n")}"
    end

    # The held saves as one local commit, with no push, and an empty list. The mode stays on.
    # First before a pull, which git refuses over uncommitted changes, and before a commit
    # that cannot wait.
    def flush(repo)
      held = messages
      return if held.empty?

      repo.commit(message(held))
      File.write(Config.pending_file, '')
    end
  end
end
