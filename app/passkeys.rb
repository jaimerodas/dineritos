# frozen_string_literal: true

require 'json'
require_relative 'page'

module Dineritos
  # /passkeys: the forms of the passkeys on /profile (lib/passkeys.rb). Each action redirects
  # back to /profile with the code of its message.
  class PasskeysPage < Page
    # The options that public/passkeys.js fetches. The challenge waits in the session.
    post '/passkeys/challenge' do
      pending = session[:passkey_challenge] = Passkeys.challenge
      content_type :json
      JSON.generate(Passkeys.creation_options(user, pending.first))
    end

    post '/passkeys' do
      Passkeys.register(user, params['credential'], session.delete(:passkey_challenge),
                        name: params['name'])
      redirect '/profile?notice=passkey_created', 303
    rescue Passkeys::Error => e
      Log.puts "✗ Llave de acceso nueva: #{e.message}"
      redirect '/profile?error=passkey', 303
    end

    post '/passkeys/delete' do
      Passkeys.delete(user.id, params['id'])
      redirect '/profile?notice=passkey_deleted', 303
    end
  end
end
