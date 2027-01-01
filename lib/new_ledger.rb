# frozen_string_literal: true

require 'fileutils'

module Dineritos
  # bin/new-ledger, for the app too: a new ledger from templates/ledger, or the missing
  # files in a ledger that exists. It never overwrites a file. The prompts belong to
  # the app (prompts/), not to the ledger.
  module NewLedger
    TEMPLATE = File.expand_path('../templates/ledger', __dir__)
    TITLE = /^[ \t]*option[ \t]+"title"[ \t].*\n?/

    # The ledger that a new person gets at their first sign-in (app/login.rb).
    STARTER = 'Mis finanzas'

    class << self
      # A ledger with its row, from the template: always main.beancount, in a new directory.
      def create(owner_id:, name:)
        Ledger.create(owner_id: owner_id, name: name).tap do |ledger|
          Ledger.lock(ledger.id) { prepare(ledger.repo_dir, title: name) }
        end
      end

      # The starter ledger as the app made it: one commit, and nothing that a person brought. The
      # person's own repo takes its place (app/ledgers.rb), so any doubt is a no.
      def untouched?(ledger)
        ledger.name == STARTER && ledger.rfc.nil? && File.directory?(ledger.repo_dir) &&
          one_commit?(LedgerRepo.for(ledger)) && Dir.glob('{incoming,pdfs}/**/*', base: ledger.dir).empty? &&
          DB.first('SELECT 1 FROM api_tokens WHERE ledger_id = ?', ledger.id).nil?
      rescue LedgerRepo::Error
        false
      end

      # Adds main.beancount only when `dir` has no *.beancount: an existing ledger keeps
      # its own main file, whatever its name. With `title`, the main file gets it as its
      # `option "title"`. Then git init if needed, and one commit of the paths of the
      # template and the main file, never the rest of the directory.
      # Yields the commit message when it commits. Returns the name of the main file.
      def prepare(dir, title: nil, &)
        message = File.directory?(dir) ? 'Configuración de Dineritos' : 'Ledger nuevo'
        FileUtils.mkdir_p(dir)
        main = Dir.glob('*.beancount', base: dir).first || 'main.beancount'
        template_files(main).each { |file| copy(file, dir) }
        write_title(File.join(dir, main), title) if title
        commit(dir, main, message, &)
        main
      end

      # The name of the ledger as `option "title"`, for Fava and the other tools. The app
      # writes it and never reads it: the name is the ledger's row. The line goes where the
      # first title line was, or at the top, and the other title lines go, because Beancount
      # keeps the last one.
      def write_title(path, name)
        text = File.exist?(path) ? File.read(path) : ''
        line = %(option "title" "#{name.gsub(/["\\]/) { |char| "\\#{char}" }}"\n)
        updated = text.gsub(TITLE, '').insert(text.index(TITLE) || 0, line)
        File.write(path, updated) unless updated == text
      end

      private

      def one_commit?(repo)
        repo.origin.nil? && repo.git('status', '--porcelain').empty? &&
          repo.git('rev-list', '--count', 'HEAD').to_i == 1
      end

      def template_files(main)
        files = Dir.glob('**/*', File::FNM_DOTMATCH, base: TEMPLATE).select { |f| File.file?(File.join(TEMPLATE, f)) }
        main == 'main.beancount' ? files : files - ['main.beancount']
      end

      def copy(file, dir)
        target = File.join(dir, file)
        return if File.exist?(target)

        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.cp(File.join(TEMPLATE, file), target)
      end

      def commit(dir, main, message)
        repo = LedgerRepo.new(dir: dir)
        repo.git('init', '-q', '-b', 'main') unless File.directory?(File.join(dir, '.git'))
        repo.git('add', '--', *(Dir.children(TEMPLATE) - ['main.beancount']), main)
        return if repo.git('diff', '--cached', '--name-only').empty?

        repo.git('commit', '-q', '-m', message)
        yield message if block_given?
      end
    end
  end
end
