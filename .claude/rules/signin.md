---
paths:
  - "app/login.rb"
  - "app/passkeys.rb"
  - "app/profile.rb"
  - "lib/signin.rb"
  - "lib/passkeys.rb"
  - "lib/api_tokens.rb"
  - "lib/postmark.rb"
  - "lib/email.rb"
  - "public/passkeys.js"
  - "app/views/login.erb"
  - "app/views/profile.erb"
  - "bin/signin-link"
  - "db/*.sql"
  - "test/signin_test.rb"
  - "test/passkeys_test.rb"
  - "test/fake_passkey.rb"
  - "test/postmark_test.rb"
  - "test/api_tokens_test.rb"
  - "test/app/passkeys_test.rb"
  - "test/app/app_test.rb"
---

# Sign-in (`app/login.rb`, `lib/signin.rb`, `lib/passkeys.rb`)

`Login` is the outer middleware. Its pages have no current ledger, and they must not read one. It sends each request without a valid session to `/login`, and puts the user in `env['dineritos.user']`. A session is valid while its user is active and its `session_version` matches. `Login` serves the static files, so a static setting (such as `static_cache_control`) goes on `Login`. On `App` it does nothing.

## API tokens (`lib/api_tokens.rb`)

- A request to `/api/` needs `Authorization: Bearer <token>`, else a JSON 401. The token names its ledger, whose owner must be active. The database keeps only its SHA-256.
- Each `/api/` route must start with `api_scope '<scope>'` (`upload`, `read` or `cfdi`). A route without it is open to every token. The check is at the route and not in `Login`, because Sinatra unescapes a path before it picks a route: `/api/%6dcp` reaches `/api/mcp`.
- `App` and its tests see no other auth. A web test of an `/api/` route passes the scope in the env.

## Email links (`lib/signin.rb`)

- There are no passwords. A link works once, for 15 minutes, and the database keeps only the SHA-256 of its token.
- `GET /login/<token>` only shows a button, because mail scanners open links. The POST signs in. The page greets an invited person (`Signin.peek` leaves the token unused). It sends `Referrer-Policy: strict-origin`, because its URL holds the token. Never `no-referrer`: the browser then posts `Origin: null`, and the protection of Sinatra drops the session.
- A used or expired link goes to `/` when the person has a session, because people go back to an app through its email.
- The first sign-in of a person with no ledger makes "Mis finanzas" (`NewLedger::STARTER`) and opens its upload. Never for the admin.
- `Email.body` writes the text and the HTML of each mail with a link. Postmark must not track the links, because they hold the token.
- `POST /login` answers the same page for every email, so it never says who has an account. The limit is 1 link a minute and 5 an hour.
- A change of email happens only when the person enters with the link sent to the new address, and the old address gets a notice. The form never says that the email is taken: the click refuses it (`Signin::EmailTaken`). Over the limit, the form shows the same notice.
- When the email fails: `kamal app exec --reuse 'bin/signin-link <email>'`.

## Passkeys (`lib/passkeys.rb`, `public/passkeys.js`)

- A person enters the first time with the link, and then makes a passkey in Mi cuenta (`/profile`). A passkey from before the names has none.
- The options come from `POST /login/challenge`, never in the page. The challenge waits in the session for 5 minutes, and the first answer removes it.
- A browser allows one request at a time, so each request aborts the one before it.
- The site is the host of `APP_URL`. A new domain makes every passkey useless.
- The app asks for no attestation, so it parses no CBOR and needs no gem: the browser gives the key as DER, and OpenSSL checks the signature (ES256 or RS256).
- A sign-in needs the UV flag, because the passkey replaces the email. It ignores the sign count, because a synced passkey always sends 0.
- The passkey routes come before `/login/:token` in `app/login.rb`. Else Sinatra takes `challenge` and `passkey` as tokens.
- Block stops the passkeys of a user. "Cerrar sesiones" keeps them.
- The server cannot change a passkey on the device: a deleted one is still offered and fails with a message, and one made before a change of email keeps the old name.
- `test/fake_passkey.rb` is an authenticator for the tests. There is no JavaScript test: use the WebAuthn panel of Chrome DevTools.
