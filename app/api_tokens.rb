# frozen_string_literal: true

module Dineritos
  # /tokens, "Conexiones": the API tokens of the current ledger, by what uses them: the iOS
  # Shortcut, an agent (MCP) and bin/cfdi. A new token shows once, in the answer to
  # its POST: never in a redirect, a log or the database.
  class App
    get('/tokens') { tokens_page }

    post '/tokens' do
      name = params['name'].to_s.strip
      scope = params['scope'].to_s
      halt 422, tokens_page(error: 'Elige para qué sirve el token.') unless ApiTokens::SCOPES.key?(scope)
      halt 422, tokens_page(error: 'Ponle un nombre al token.') if name.empty?

      cache_control :no_store
      tokens_page(new_token: ApiTokens.create(Ledger.current.id, name, scope), new_scope: scope)
    end

    post '/tokens/revoke' do
      ApiTokens.revoke(Ledger.current.id, params['token'].to_s)
      redirect '/tokens?notice=revoked', 303
    end

    helpers do
      def tokens_page(new_token: nil, new_scope: nil, error: nil)
        notice = 'Token revocado: lo que lo usaba ya no entra.' if params['notice'] == 'revoked'
        erb :tokens, locals: { tokens: ApiTokens.for_ledger(Ledger.current.id).group_by { it['scope'] },
                               new_token:, new_scope:, notice:, error: }
      end
    end
  end
end
