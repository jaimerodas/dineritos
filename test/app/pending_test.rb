# frozen_string_literal: true

require 'test_helper'
require 'rack/test'
require 'fake_github'

# "Varios cambios" on a real clone with a local remote: the saves of a person wait in the
# clone, and "Guardar todo" is one commit and one push.
class PendingRoutesTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers
  include LedgerRepoTestGit

  OXXO = %(2026-02-01 * "OXXO" "cafe"\n  Assets:BBVA  -50.00 MXN\n  Expenses:Comida\n)
  RENTA = %(2026-02-02 * "RENTA" "febrero"\n  Assets:BBVA  -9000.00 MXN\n  Expenses:Comida\n)
  MAIN = <<~BEANCOUNT
    2026-01-01 open Assets:BBVA
    2026-01-01 open Expenses:Comida
    2026-01-01 open Expenses:Casa
    include "a.beancount"
    include "b.beancount"
  BEANCOUNT

  def app = Dineritos::App

  def setup
    @dineritos_head = run_git(Dir.pwd, 'rev-parse', 'HEAD').strip
    @dir = enter_test_ledger
    @tmp = Dir.mktmpdir
    @origin = File.join(@tmp, 'origin.git')
    run_git(@tmp, 'init', '-q', '--bare', '-b', 'main', 'origin.git')
    { 'main.beancount' => MAIN, 'a.beancount' => OXXO, 'b.beancount' => RENTA }.each do |name, text|
      File.write(File.join(@dir, name), text)
    end
    run_git(@dir, 'init', '-q', '-b', 'main')
    commit_all(@dir, 'inicio')
    run_git(@dir, 'remote', 'add', 'origin', @origin)
    run_git(@dir, 'push', '-q', '-u', 'origin', 'main')
    rledger('--version')
  end

  def teardown
    leave_test_ledger
    FileUtils.remove_entry(@tmp)
    assert_equal @dineritos_head, run_git(Dir.pwd, 'rev-parse', 'HEAD').strip
  end

  def commit_all(dir, message)
    run_git(dir, 'add', '-A')
    run_git(dir, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false',
            'commit', '-q', '-m', message)
  end

  def edit(file, original)
    post '/edit', file: file, line: 1, original: original, content: original.sub('Expenses:Comida', 'Expenses:Casa')
    assert_equal 204, last_response.status, last_response.body
  end

  def subjects(dir) = run_git(dir, 'log', '--format=%s').lines(chomp: true)
  def dirty = run_git(@dir, 'status', '--porcelain')

  # The switch is an icon with no words, so its name is in the label. The bar shows the same
  # icon next to the name.
  SWITCH = '<button type="submit" class="square" aria-label="Varios cambios" title="Varios cambios"><svg class="icon"'

  def test_the_switch_turns_the_mode_on_and_returns_to_the_page
    post '/pending', back: '/journal?account=Expenses&period=2026'

    assert_equal 303, last_response.status
    assert_equal '/journal?account=Expenses&period=2026', URI(last_response.location).request_uri
    assert_predicate Dineritos::Pending, :on?
  end

  def test_edits_in_two_files_wait_and_guardar_todo_is_one_commit_and_one_push
    post '/pending'
    edit('a.beancount', OXXO)
    edit('b.beancount', RENTA)

    assert_equal ['inicio'], subjects(@dir)
    assert_includes File.read(File.join(@dir, 'a.beancount')), 'Expenses:Casa'
    get '/inbox'
    assert_includes last_response.body, '<span class="status pending">2 pendientes</span>'
    assert_includes last_response.body, '<li>Edición a.beancount: 2026-02-01 OXXO'

    post '/pending/save', back: '/inbox'

    assert_equal '/inbox?pending=ok', URI(last_response.location).request_uri
    assert_equal ['2 cambios', 'inicio'], subjects(@origin)
    assert_equal "Edición a.beancount: 2026-02-01 OXXO\nEdición b.beancount: 2026-02-02 RENTA",
                 run_git(@origin, 'log', '-1', '--format=%b').strip
    assert_empty dirty
    refute_predicate Dineritos::Pending, :on?
    get '/inbox?pending=ok'
    assert_includes last_response.body, 'Cambios guardados'
  end

  def test_one_held_edit_keeps_the_message_of_an_edit
    post '/pending'
    edit('a.beancount', OXXO)
    post '/pending/save'

    assert_equal 'Edición a.beancount: 2026-02-01 OXXO', subjects(@origin).first
    assert_includes run_git(@origin, 'log', '-1', '--format=%b'), "Antes:\n#{OXXO}"
  end

  def test_without_the_mode_an_edit_goes_up_at_once
    edit('a.beancount', OXXO)

    assert_equal 'Edición a.beancount: 2026-02-01 OXXO', subjects(@origin).first
  end

  def test_an_edit_that_adds_an_error_is_refused_at_once_and_is_not_held
    post '/pending'
    post '/edit', file: 'a.beancount', line: 1, original: OXXO, content: OXXO.sub('Expenses:Comida', 'Expenses:Nada')

    assert_equal 422, last_response.status
    assert_empty Dineritos::Pending.messages
    assert_empty dirty
  end

  def test_descartar_puts_the_ledger_back_and_ends_the_mode
    post '/pending'
    edit('a.beancount', OXXO)
    File.write(File.join(@dir, 'config', 'nuevo.yaml'), "a: 1\n")

    post '/pending/discard', back: '/inbox'

    assert_equal '/inbox', URI(last_response.location).request_uri
    assert_equal OXXO, File.read(File.join(@dir, 'a.beancount'))
    assert_empty dirty
    assert_equal ['inicio'], subjects(@origin)
    refute_predicate Dineritos::Pending, :on?
  end

  # A stale tab: the mode ended in another one, so nothing is there to lose.
  def test_descartar_without_the_mode_touches_nothing
    File.write(File.join(@dir, 'a.beancount'), RENTA)

    post '/pending/discard'

    assert_equal RENTA, File.read(File.join(@dir, 'a.beancount'))
  end

  # git refuses to pull over uncommitted changes, so Actualizar commits the held edits first.
  # They go up with "Guardar todo".
  def test_actualizar_commits_the_held_edits_and_then_pulls
    other = File.join(@tmp, 'laptop')
    run_git(@tmp, 'clone', '-q', @origin, 'laptop')
    File.write(File.join(other, 'nota.txt'), "hola\n")
    commit_all(other, 'laptop')
    run_git(other, 'push', '-q')
    post '/pending'
    edit('a.beancount', OXXO)

    post '/ledger/pull', back: '/journal'

    assert_equal '/journal?pull=ok', URI(last_response.location).request_uri
    assert_equal ['Edición a.beancount: 2026-02-01 OXXO', 'laptop', 'inicio'], subjects(@dir)
    assert_equal %w[laptop inicio], subjects(@origin)
    assert_empty Dineritos::Pending.messages
    assert_predicate Dineritos::Pending, :on?

    post '/pending/save'

    assert_equal 'Edición a.beancount: 2026-02-01 OXXO', subjects(@origin).first
    refute_predicate Dineritos::Pending, :on?
  end

  def test_a_push_that_fails_keeps_the_commit_and_the_bar_offers_to_try_again
    post '/pending'
    edit('a.beancount', OXXO)
    File.rename(@origin, "#{@origin}.gone")

    post '/pending/save', back: '/inbox'

    assert_match(%r{\A/inbox\?pending=git\+pull}, URI(last_response.location).request_uri)
    assert_equal 'Edición a.beancount: 2026-02-01 OXXO', subjects(@dir).first
    assert_predicate Dineritos::Pending, :on?
    get URI(last_response.location).request_uri
    assert_includes last_response.body, 'Guardado en el servidor, pero no se pudo subir: git pull'
    assert_includes last_response.body, '<button type="submit">Reintentar</button>'

    File.rename("#{@origin}.gone", @origin)
    post '/pending/save'

    assert_equal 'Edición a.beancount: 2026-02-01 OXXO', subjects(@origin).first
    refute_predicate Dineritos::Pending, :on?
  end

  def test_back_is_a_plain_path_of_the_ledger_or_the_start
    ['//evil.example/x', 'https://evil.example/', '/\\evil.example', "/a\r\nx: y", ''].each do |back|
      post '/pending', back: back

      assert_equal '/', URI(last_response.location).request_uri, back
    end
  end

  def test_the_bar_sends_back_this_page_without_the_answer_of_an_earlier_save
    post '/pending'

    get '/inbox?pending=ok&x=1', {}, 'SCRIPT_NAME' => LEDGER_ROOT

    assert_includes last_response.body, '<input type="hidden" name="back" value="/inbox?x=1">'
    assert_includes last_response.body, %(<form method="post" action="#{LEDGER_ROOT}/pending/save">)
    assert_ledger_links last_response.body
  end

  def test_the_switch_shows_on_the_journal_until_the_mode_is_on
    get '/journal?period=2026'

    assert_includes last_response.body, SWITCH

    post '/pending'
    get '/journal?period=2026'

    refute_includes last_response.body, SWITCH
    assert_includes last_response.body, '</svg> <b>Varios cambios.</b>'
    assert_includes last_response.body, 'Nada pendiente: cada cambio que guardes espera aquí.'
  end
end
