# frozen_string_literal: true

require 'digest'
require 'securerandom'
require 'time'

module Dineritos
  # The bearer tokens of /api/. A token names its ledger and has one scope: `upload` sends
  # PDFs to the Bandeja of that ledger (the iOS Shortcut), `read` reads the ledger at
  # /api/mcp (Claude), and `cfdi` sends tax documents to /api/cfdi (bin/cfdi). As with
  # Signin, a token is 32 random bytes and the database keeps only their SHA-256, so a copy
  # of the database opens nothing. The rows come back as
  # hashes: token_sha256 (the id for revoking), name, scope and last_used_at.
  module ApiTokens
    # Each scope and the section of Conexiones that makes its tokens.
    SCOPES = { 'upload' => 'Shortcuts de iOS', 'read' => 'MCP', 'cfdi' => 'Facturas del SAT' }.freeze

    class << self
      # The raw token. The caller shows it once; nothing keeps it.
      def create(ledger_id, name, scope = 'upload')
        raw = SecureRandom.urlsafe_base64(32)
        DB.execute('INSERT INTO api_tokens (token_sha256, ledger_id, name, scope) VALUES (?, ?, ?, ?)',
                   digest(raw), ledger_id, name, scope)
        raw
      end

      def for_ledger(ledger_id)
        DB.execute('SELECT token_sha256, name, scope, last_used_at FROM api_tokens WHERE ledger_id = ? ORDER BY rowid',
                   ledger_id)
      end

      # The ledger in the WHERE, so a ledger cannot revoke the token of another.
      def revoke(ledger_id, token_sha256)
        DB.execute('DELETE FROM api_tokens WHERE ledger_id = ? AND token_sha256 = ?', ledger_id, token_sha256)
      end

      # [ledger id, scope] of the token, or nil, and the token records its use. The owner
      # of the ledger must be active: a blocked user keeps no door, because an upload can
      # cost a model call.
      def find(raw, now: Time.now)
        DB.first('UPDATE api_tokens SET last_used_at = ? WHERE token_sha256 = ? AND ledger_id IN ' \
                 '(SELECT ledgers.id FROM ledgers JOIN users ON users.id = ledgers.owner_id ' \
                 "WHERE users.status = 'active') RETURNING ledger_id, scope", now.getutc.iso8601, digest(raw))
          &.values_at('ledger_id', 'scope')
      end

      private

      def digest(raw) = Digest::SHA256.hexdigest(raw.to_s)
    end
  end
end
