# frozen_string_literal: true

require 'json'
require 'fileutils'

module CfdiCli
  # What bin/cfdi keeps between runs, in ~/.config/dineritos/cfdi.json: where Dineritos is,
  # the folder of the zips, and where each secret is. A secret in 1Password is here as its
  # reference (op://...), and the certificate and the key can be paths. The password of the
  # e.firma is never here: without a reference, bin/cfdi asks for it each time. A token
  # that is not in 1Password is the one secret that the file holds, so only its owner reads it.
  Settings = Struct.new(:url, :folder, :cer, :key, :password, :token) do
    def self.path(env = ENV)
      File.join(env['XDG_CONFIG_HOME'] || File.join(Dir.home, '.config'), 'dineritos', 'cfdi.json')
    end

    def self.load(path = self.path)
      new(**JSON.parse(File.read(path)).slice(*members.map(&:to_s)).transform_keys(&:to_sym)) if File.exist?(path)
    end

    def save(path = self.class.path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#{JSON.pretty_generate(to_h.compact)}\n", perm: 0o600)
      File.chmod(0o600, path)
    end
  end
end
