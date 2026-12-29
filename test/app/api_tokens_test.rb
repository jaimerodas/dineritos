# frozen_string_literal: true

require 'test_helper'
require 'rack/test'
require 'digest'

# /tokens: the API tokens of the current ledger.
class ApiTokensPageTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  Tokens = Dineritos::ApiTokens

  def setup
    enter_db_ledger
    @other = Dineritos::Ledger.create(owner_id: 1, name: 'Otro').id
  end

  def teardown = leave_test_ledger

  def app = Dineritos::App

  def in_ledger = { 'SCRIPT_NAME' => LEDGER_ROOT }

  def test_the_page_lists_only_the_tokens_of_this_ledger
    Tokens.create('test', 'iPhone de Ana')
    Tokens.create(@other, 'iPad de Beto')

    get '/tokens', {}, in_ledger

    assert_equal 200, last_response.status
    assert_includes last_response.body, 'iPhone de Ana'
    refute_includes last_response.body, 'iPad de Beto'
    assert_includes last_response.body, 'Revocar'
    assert_ledger_links(last_response.body)
  end

  # The section of a scope: its tokens, its steps and the form of a new one.
  def section(scope) = last_response.body[%r{<section id="#{scope}">.*?</section>}m]

  def test_each_use_has_its_section_with_the_steps
    with_env('APP_URL' => 'https://dineritos.test') { get '/tokens', {}, in_ledger }

    { 'upload' => 'https://dineritos.test/api/upload', 'read' => 'https://dineritos.test/api/mcp',
      'cfdi' => 'corre <code>bin/cfdi</code>' }.each do |scope, step|
      assert_includes section(scope), step
      assert_includes section(scope), %(name="scope" value="#{scope}")
    end
  end

  # The answer to the POST is the only place the raw token ever shows.
  def test_create_shows_the_raw_token_once_and_stores_only_its_hash
    post '/tokens', { name: 'iPhone', scope: 'upload' }, in_ledger

    assert_equal 200, last_response.status
    raw = last_response.body[/value="([A-Za-z0-9_-]{43,})"/, 1]
    assert raw, 'the page shows the token'
    assert_equal %w[test upload], Tokens.find(raw)
    assert_equal([Digest::SHA256.hexdigest(raw)], Tokens.for_ledger('test').map { |token| token['token_sha256'] })
    assert_includes last_response.headers['cache-control'].to_s, 'no-store'
    assert_ledger_links(last_response.body)

    get '/tokens', {}, in_ledger

    refute_includes last_response.body, raw
  end

  # The new token and its row are in the section of its scope, with the steps open.
  def test_a_new_token_is_in_its_section
    %w[read cfdi].each do |scope|
      post '/tokens', { name: "Para #{scope}", scope: scope }, in_ledger

      raw = section(scope)[/id="new-token" value="([A-Za-z0-9_-]{43,})"/, 1]
      assert_equal ['test', scope], Tokens.find(raw)
      assert_includes section(scope), "<th scope=\"row\">Para #{scope}</th>"
      assert_equal 1, last_response.body.scan('<details open>').size
      assert_includes section(scope), '<details open>'
    end
  end

  def test_create_needs_a_known_scope
    ['', 'admin'].each do |scope|
      post '/tokens', { name: 'iPhone', scope: scope }, in_ledger

      assert_equal 422, last_response.status
      assert_includes last_response.body, 'class="error"'
    end
    assert_empty Tokens.for_ledger('test')
  end

  def test_create_needs_a_name
    post '/tokens', { name: '  ', scope: 'upload' }, in_ledger

    assert_equal 422, last_response.status
    assert_includes last_response.body, '<p class="error" role="alert">Ponle un nombre al token.</p>'
    assert_includes last_response.body, 'aria-label="Menú"', 'the page, not a bare line'
    assert_empty Tokens.for_ledger('test')
  end

  def test_revoke_removes_the_token_and_returns_to_the_list
    raw = Tokens.create('test', 'iPhone')

    post '/tokens/revoke', { token: Digest::SHA256.hexdigest(raw) }, in_ledger

    assert_equal 303, last_response.status
    assert_equal "#{LEDGER_ROOT}/tokens", URI(last_response.location).path
    assert_nil Tokens.find(raw)
  end

  def test_a_token_of_another_ledger_cannot_be_revoked_from_this_one
    raw = Tokens.create(@other, 'iPad')

    post '/tokens/revoke', { token: Digest::SHA256.hexdigest(raw) }, in_ledger

    assert_equal @other, Tokens.find(raw)&.first
  end
end
