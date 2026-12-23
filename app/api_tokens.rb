# frozen_string_literal: true

module Dineritos
  # /tokens: the API tokens of the current ledger. The iOS Shortcut sends one to upload to
  # this ledger, and Claude sends one to read it. A new token shows once, in the answer to
  # its POST: never in a redirect, a log or the database.
  class App
    get('/tokens') { tokens_page }

    post '/tokens' do
      name = params['name'].to_s.strip
      scope = params['scope'].to_s
      halt 422, 'Ponle un nombre al token' if name.empty?
      halt 422, 'Elige para qué sirve el token' unless ApiTokens::SCOPES.key?(scope)

      cache_control :no_store
      tokens_page(new_token: ApiTokens.create(Ledger.current.id, name, scope), new_scope: scope)
    end

    post '/tokens/revoke' do
      ApiTokens.revoke(Ledger.current.id, params['token'].to_s)
      redirect '/tokens', 303
    end

    helpers do
      def tokens_page(new_token: nil, new_scope: nil)
        erb :tokens, locals: { tokens: ApiTokens.for_ledger(Ledger.current.id), new_token:, new_scope: }
      end
    end
  end
end
