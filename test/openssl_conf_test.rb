# frozen_string_literal: true

require 'test_helper'
require 'open3'

# config/openssl.cnf, which the image and the backup of the server set as OPENSSL_CONF.
# OpenSSL reads it once, at the start of a process, so the handshake runs in a child.
class OpensslConfTest < Minitest::Test
  CONF = File.expand_path('../config/openssl.cnf', __dir__)

  # A server with the groups of ARGV, and a client with no groups of its own. Prints the group.
  HANDSHAKE = <<~RUBY
    require 'openssl'
    require 'socket'
    key = OpenSSL::PKey::EC.generate('secp384r1')
    cert = OpenSSL::X509::Certificate.new
    cert.public_key = key
    cert.not_before = Time.now - 60
    cert.not_after = Time.now + 60
    cert.sign(key, 'SHA384')
    context = OpenSSL::SSL::SSLContext.new
    context.add_certificate(cert, key)
    context.groups = ARGV.fetch(0)
    ours, theirs = UNIXSocket.pair
    server = Thread.new { OpenSSL::SSL::SSLSocket.new(theirs, context).accept }
    client = OpenSSL::SSL::SSLSocket.new(ours).connect
    server.join
    print client.group
  RUBY

  def test_post_quantum_goes_first
    assert_equal 'X25519MLKEM768', group_with('X25519:P-384:X25519MLKEM768')
  end

  # Backblaze has no post-quantum group.
  def test_p384_goes_before_x25519
    assert_equal 'secp384r1', group_with('X25519:P-384')
  end

  # Banxico picks it, and its rates are public.
  def test_x25519_still_connects
    assert_equal 'x25519', group_with('X25519')
  end

  private

  def group_with(server_groups)
    out, err, status = Open3.capture3({ 'OPENSSL_CONF' => CONF }, RbConfig.ruby, '-e', HANDSHAKE, server_groups)
    assert_predicate status, :success?, err
    out
  end
end
