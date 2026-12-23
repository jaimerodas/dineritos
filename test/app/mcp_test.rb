# frozen_string_literal: true

require 'test_helper'
require 'rack/test'

# /api/mcp, as Login passes it on for a `read` token: the protocol, and the tools through it.
class McpTest < Minitest::Test
  include Rack::Test::Methods
  include TestHelpers

  def setup = enter_test_ledger
  def teardown = leave_test_ledger

  def app = Dineritos::App

  def rpc(method, id: 1, scope: 'read', **params)
    post '/api/mcp', JSON.generate({ jsonrpc: '2.0', id: id, method: method, params: params }.compact),
         'CONTENT_TYPE' => 'application/json', 'dineritos.api_scope' => scope
    JSON.parse(last_response.body) unless last_response.body.empty?
  end

  def test_initialize_answers_the_version_of_the_client_and_the_instructions
    answer = rpc('initialize', protocolVersion: '2025-03-26', capabilities: {}, clientInfo: { name: 'claude' })

    assert_equal 200, last_response.status
    assert_equal 'application/json', last_response.media_type
    assert_equal [1, '2.0'], answer.values_at('id', 'jsonrpc')
    assert_equal '2025-03-26', answer.dig('result', 'protocolVersion')
    assert_equal({ 'tools' => {} }, answer.dig('result', 'capabilities'))
    assert_includes answer.dig('result', 'instructions'), '`contexto`'
  end

  def test_an_unknown_version_gets_the_newest_one_of_the_server
    assert_equal '2025-06-18', rpc('initialize', protocolVersion: '2099-01-01').dig('result', 'protocolVersion')
  end

  def test_a_notification_gets_no_answer
    assert_nil rpc('notifications/initialized', id: nil)
    assert_equal 202, last_response.status
  end

  def test_ping_answers_empty
    assert_equal({}, rpc('ping', id: 'a')['result'])
  end

  # Each tool says that it only reads, so Claude can run it without asking.
  def test_tools_list_gives_each_tool_with_its_schema
    tools = rpc('tools/list').dig('result', 'tools')

    assert_equal(%w[contexto resultados balance movimientos consulta], tools.map { |tool| tool['name'] })
    tools.each do |tool|
      assert_equal 'object', tool.dig('inputSchema', 'type'), tool['name']
      assert_equal({ 'readOnlyHint' => true }, tool['annotations'], tool['name'])
      refute_empty tool['title']
      assert_respond_to Dineritos::LedgerTools, tool['name']
    end
  end

  def test_a_tool_call_answers_its_text
    csv = "account,total\nExpenses:Comida,120.50 MXN\n"
    answer = Dineritos::Reports.stub(:capture, ->(*) { [csv, '', 0] }) do
      rpc('tools/call', name: 'consulta', arguments: { bql: 'SELECT account, sum(position) AS total' })
    end

    assert_equal({ 'content' => [{ 'type' => 'text', 'text' => csv }], 'isError' => false }, answer['result'])
  end

  # The model reads the reason and tries again: a refusal, a failed query, a tool that does not exist.
  def test_a_failed_tool_call_is_an_answer_with_the_reason
    refused = rpc('tools/call', name: 'consulta', arguments: { bql: 'CREATE TABLE t (a int)' })
    failed = Dineritos::Reports.stub(:capture, ->(*) { ['', 'error: syntax error at position 7', 1] }) do
      rpc('tools/call', name: 'consulta', arguments: { bql: 'SELECT ,' })
    end
    unknown = rpc('tools/call', name: 'send', arguments: {})

    assert_equal [true, 'Solo consultas que empiezan con SELECT'], error_of(refused)
    assert_equal [true, 'error: syntax error at position 7'], error_of(failed)
    assert_equal [true, 'No existe la herramienta send'], error_of(unknown)
  end

  def test_an_unknown_method_is_a_json_rpc_error
    assert_equal(-32_601, rpc('resources/list').dig('error', 'code'))
  end

  def test_a_body_that_is_not_one_message_is_refused
    ['{', '[]', '"ping"'].each do |body|
      post '/api/mcp', body, 'dineritos.api_scope' => 'read'

      assert_equal 400, last_response.status, body
      assert_equal(-32_700, JSON.parse(last_response.body).dig('error', 'code'))
    end
  end

  # The client asks for a stream; the protocol wants a 405 when there is none.
  def test_get_is_not_allowed
    get '/api/mcp', {}, 'dineritos.api_scope' => 'read'

    assert_equal 405, last_response.status
    assert_equal 'POST', last_response.headers['allow']
  end

  def test_a_token_that_uploads_reads_nothing
    [-> { rpc('tools/list', scope: 'upload') }, -> { rpc('tools/list', scope: nil) },
     -> { get '/api/mcp', {}, 'dineritos.api_scope' => 'upload' }].each do |request|
      request.call

      assert_equal 401, last_response.status
      assert_equal({ 'error' => 'Token inválido' }, JSON.parse(last_response.body))
    end
  end

  private

  def error_of(answer) = [answer.dig('result', 'isError'), answer.dig('result', 'content', 0, 'text')]
end
