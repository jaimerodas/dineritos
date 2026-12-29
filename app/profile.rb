# frozen_string_literal: true

require 'uri'
require_relative 'page'

module Dineritos
  # /profile, "Mi cuenta": the name, the email, the passkeys (their forms post to PasskeysPage)
  # and the sessions of the signed-in user. Each action redirects back to /profile with the code
  # of its message. /profile/usage is their use of the model, month by month.
  class ProfilePage < Page
    NOTICES = {
      'name' => 'Nombre guardado.',
      'email' => 'Te mandamos un enlace al correo nuevo. Entra con él para usarlo. Sirve 15 minutos.',
      'signed_out' => 'Se cerraron tus otras sesiones.',
      'passkey_created' => 'Listo: la próxima vez, entra con esta llave de acceso.',
      'passkey_deleted' => 'Llave borrada: ya no sirve. Bórrala también de tu dispositivo o gestor de contraseñas.'
    }.freeze

    ERRORS = {
      'email' => 'Escribe un correo válido.',
      'same' => 'Ese ya es tu correo.',
      'mail' => 'No se pudo mandar el correo. Prueba otra vez.',
      'passkey' => 'No se creó la llave de acceso. Si este dispositivo ya tiene una, no hace falta otra.'
    }.freeze

    get '/profile' do
      erb :profile, locals: { passkeys: Passkeys.for_user(user.id), notice: NOTICES[params['notice']],
                              error: ERRORS[params['error']] }
    end

    get('/profile/usage') { erb :profile_usage }

    post '/profile/name' do
      Users.rename(user.id, params['name'])
      redirect '/profile?notice=name', 303
    end

    # The email changes when the person enters with the link that goes to the new one.
    # Over the limit of links nothing goes, and the page says the same as when one goes,
    # because a second submit within the minute (a double tap, a password manager) is the
    # usual way to get there.
    post '/profile/email' do
      email = params['email'].to_s.strip
      redirect '/profile?error=email', 303 unless URI::MailTo::EMAIL_REGEXP.match?(email)
      redirect '/profile?error=same', 303 if email.casecmp?(user.email)

      Signin.change_email(user, email)
      redirect '/profile?notice=email', 303
    rescue Postmark::Error => e
      Log.puts "✗ No se pudo mandar el enlace del correo nuevo: #{e.message}"
      redirect '/profile?error=mail', 303
    end

    # Every cookie with the old session_version is out, and this one takes the new version.
    post '/profile/sign_out' do
      Users.sign_out_everywhere(user.id)
      session[:session_version] = Users.find(user.id).session_version
      redirect '/profile?notice=signed_out', 303
    end
  end
end
