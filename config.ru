# frozen_string_literal: true

require_relative 'app/app'
require_relative 'app/login'
require_relative 'app/admin'
require_relative 'app/passkeys'
require_relative 'app/profile'
require_relative 'app/ledgers'
require_relative 'app/ledger_scope'

# The database, the first admin, and the ledger of the single-user layout, moved once.
Dineritos::Migration.run
# Each ledger's job log marks the jobs that a restart cut short, and its Bandeja takes
# back the uploads that have no answer yet.
Dineritos::Ledger.all.each do |ledger|
  Dineritos::Ledger.with(ledger) do
    Dineritos::App.jobs
    Dineritos::App.inbox_worker
  end
end

map '/up' do
  run ->(_env) { [200, { 'content-type' => 'text/plain' }, ['ok']] }
end

# Login first: the sign-in pages run with no current ledger. Admin, PasskeysPage,
# ProfilePage and Ledgers serve the pages outside a ledger. LedgerScope then gives each
# request the ledger of its /l/<id>/ path.
map '/' do
  use Dineritos::Login
  use Dineritos::Admin
  use Dineritos::PasskeysPage
  use Dineritos::ProfilePage
  use Dineritos::Ledgers
  use Dineritos::LedgerScope
  run Dineritos::App
end
