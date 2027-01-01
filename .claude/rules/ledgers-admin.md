---
paths:
  - "app/ledgers.rb"
  - "app/admin.rb"
  - "app/profile.rb"
  - "app/passkeys.rb"
  - "app/page.rb"
  - "app/ledger_settings.rb"
  - "app/ledger_repo.rb"
  - "app/settings_menu.rb"
  - "app/api_tokens.rb"
  - "lib/ledger.rb"
  - "lib/users.rb"
  - "lib/new_ledger.rb"
  - "bin/new-ledger"
  - "templates/**/*"
  - "app/views/ledger*.erb"
  - "app/views/admin*.erb"
  - "app/views/profile*.erb"
  - "app/views/delete.erb"
  - "app/views/tokens.erb"
  - "app/views/_deploy_key.erb"
  - "app/views/_person_ledgers.erb"
  - "app/views/_usage.erb"
  - "test/app/ledgers_test.rb"
  - "test/app/admin_test.rb"
  - "test/app/profile_test.rb"
  - "test/app/ledger_settings_test.rb"
  - "test/app/api_tokens_test.rb"
  - "test/ledger_test.rb"
  - "test/users_test.rb"
  - "test/new_ledger_test.rb"
---

# Ledgers, people and the admin (`app/ledgers.rb`, `app/admin.rb`, `app/profile.rb`)

The pages outside a ledger are Sinatra middlewares between `Login` and `LedgerScope`. They inherit `Page` (`app/page.rb`) and pass down every path that they do not route. They have no current ledger: a page names its ledger by id and checks the owner.

`SettingsMenu` (`app/settings_menu.rb`) is the menu of Configuración, in place of the menu of the app: the pages of the ledger (`App`), then Mi cuenta, Uso del modelo, Ledgers and Usuarios (`Page`). A new settings page goes in its constants. "‹ Volver" goes to the ledger that the person opened last, and never says its name, because a change of ledger is a choice of its own. `LedgerScope` keeps the id in the session, and `Page#last_ledger` checks the owner again.

- `Ledgers` owns `/`, `/ledgers` (the list) and `/ledgers/…`. The owner deletes a ledger from its General, and from the list only one that is not connected. A new ledger is the template (`NewLedger`) and then `/upload`, or the person's own repo: the connect page makes a deploy key, the person adds it with write access, and the app clones over SSH. When it connects, the starter ledger goes if it is as the app made it (`NewLedger.untouched?`). A person has at most 5 ledgers (`MAX_LEDGERS`), because each one holds two threads from boot.
- `Admin` owns `/admin/…`. There is no sign-up: the admin invites each person, with a link that lives 7 days (`Signin.invite`). The mail and the page of the link say the admin's name from Mi cuenta. Block and "Cerrar sesiones" add 1 to `session_version`. An empty cap means 3 USD. The admin cannot act on their own row, so the only admin cannot lock themselves out. They can delete the ledger of another user, but not open it.
- `PasskeysPage` owns the POSTs of `/passkeys…`, whose forms are in Mi cuenta. The delete has the user in its `WHERE`.
- `ProfilePage` owns `/profile`, "Mi cuenta", and `/profile/usage`. "Cerrar las otras sesiones" adds 1 to `session_version` and gives this cookie the new one. The path is not `/account`, because `/accounts` is the bank accounts of a ledger.
- The use of the model comes from `Usage.history`, except the failures, which come from the job log of each ledger. So a deleted ledger takes its failures with it.

Deletes:

- `Ledger.destroy` deletes the folders of the ledger in the bucket (`Ledger#bucket_folders`), then `ledgers/<id>/`, then the rows. The bucket is the step that can fail (502), so the row stays until the rest is gone, and a second click finishes.
- A new kind of file in the bucket needs its folder in `bucket_folders`. Never delete by the prefix alone: the adopted ledger has `frijolero`, which also holds every other ledger and the backups.
- A job or a classification in progress gives 409, because a job writes to the bucket and the ledger after its model call.
- "Borrar usuario" works only on an invited or blocked user, so nothing new starts during the delete. It runs `Ledger.destroy` on each ledger, then `Users.delete`, which the foreign key of `ledgers` refuses before that.

Inside a ledger:

- `/ledger` (`app/ledger_settings.rb`), "General", renames it, sets its RFC (see `cfdi.md`) and leads to its delete.
- `/ledger/repo` (`app/ledger_repo.rb`), "Repositorio", changes its main file, adds a remote, and exports HEAD as `.tar.gz`. It refuses a main file that reaches no transaction while the current one does, because every report would be zero. It never makes a key for a ledger with an origin, because the remote already trusts the key that the ledger has.
- `/tokens` (`app/api_tokens.rb`), "Conexiones", makes and revokes the API tokens, one section for each scope (`ApiTokens::SCOPES`), and shows a new token once. `bin/cfdi` and the docs name the sections and the path.
- The name of a ledger is its row. A new ledger, a connect, a rename and a change of main file also write it as `option "title"` (`NewLedger.write_title`), for Fava. The app never reads that line. A name is one line (`Ledger.clean_name`), because a line break would start a directive.
- `NewLedger.prepare(dir)` makes a ledger from `templates/ledger`, or adds the missing files to one that exists. `bin/new-ledger` is a thin script over it.
