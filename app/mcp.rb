# frozen_string_literal: true

module Dineritos
  # /api/mcp: a Model Context Protocol server over the ledger of the token, so Claude can
  # read it (a custom connector of claude.ai, with a `read` token as its API key). It is
  # the Streamable HTTP transport with no stream and no session: each POST is one JSON-RPC
  # message, and its answer is plain JSON. The tools are LedgerTools.
  class App
    # Newest first. The answer to `initialize` is the client's version when it is one of
    # these, else the first.
    MCP_VERSIONS = %w[2025-06-18 2025-03-26].freeze

    MCP_INSTRUCTIONS = <<~TEXT.tr("\n", ' ').strip
      Dineritos: el ledger de Beancount de esta persona, hecho con sus estados de cuenta. Solo se lee.
      Los datos de una cuenta llegan hasta el cierre de su último estado de cuenta, no hasta hoy: llama
      primero a `contexto`, y di hasta qué fecha llegan los datos cuando la respuesta dependa de eso.
      Los montos llevan el signo del ledger: un gasto y un activo son positivos; un ingreso, una deuda
      y el capital son negativos. La moneda es MXN, salvo donde una fila dice otra.
    TEXT

    MCP_HELLO = { capabilities: { tools: {} }, serverInfo: { name: 'dineritos', version: '1' },
                  instructions: MCP_INSTRUCTIONS }.freeze

    post '/api/mcp' do
      api_scope 'read'
      content_type :json
      message = mcp_message
      halt 202 unless message['id'] # a notification, which gets no answer

      JSON.generate({ jsonrpc: '2.0', id: message['id'] }.merge(mcp_answer(message)))
    end

    # The client asks for a stream to listen to. There is none.
    get '/api/mcp' do
      api_scope 'read'
      halt 405, { 'allow' => 'POST' }, ''
    end

    helpers do
      # One JSON-RPC message. A batch (an array) left the protocol in 2025-06-18.
      def mcp_message
        message = JSON.parse(request.body.read)
        raise JSON::ParserError unless message.is_a?(Hash)

        message
      rescue JSON::ParserError
        halt 400, JSON.generate(jsonrpc: '2.0', id: nil, error: { code: -32_700, message: 'Parse error' })
      end

      def mcp_answer(message)
        params = message['params'].is_a?(Hash) ? message['params'] : {}
        case message['method']
        when 'initialize' then { result: MCP_HELLO.merge(protocolVersion: mcp_version(params['protocolVersion'])) }
        when 'ping' then { result: {} }
        when 'tools/list' then { result: { tools: LedgerTools::TOOLS } }
        when 'tools/call' then { result: mcp_call(params) }
        else { error: { code: -32_601, message: "Method not found: #{message['method']}" } }
        end
      end

      def mcp_version(asked) = MCP_VERSIONS.include?(asked) ? asked : MCP_VERSIONS.first

      # A refusal or a failed query is an answer with isError, so the model reads the
      # reason and tries again.
      def mcp_call(params)
        { content: [{ type: 'text', text: LedgerTools.call(params['name'], params['arguments']) }], isError: false }
      rescue Reports::Error, ArgumentError => e
        { content: [{ type: 'text', text: e.message }], isError: true }
      end
    end
  end
end
