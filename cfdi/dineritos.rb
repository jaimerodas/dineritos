# frozen_string_literal: true

require 'json'
require 'net/http'

module CfdiCli
  # Dineritos's /api/cfdi, with a token of "Facturas del SAT": `latest` reads the day of the
  # ledger's latest documents, and `upload` sends one XML. Only XML goes there: nothing of
  # the e.firma is in this class.
  class Dineritos
    class Error < StandardError; end

    Sent = Data.define(:result, :detail)

    TRIES = 3
    RESULTS = { 201 => :new, 200 => :known, 422 => :rejected }.freeze
    NETWORK = [SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, EOFError].freeze

    # `request` is ->(method, body) { [code, body] }: the tests give their own.
    def initialize(url, token, request: nil, pause: 3)
      @uri = URI.join(url, '/api/cfdi')
      @headers = { 'Authorization' => "Bearer #{token}", 'Content-Type' => 'application/xml' }
      @request = request || method(:over_http)
      @pause = pause
    end

    # { 'rfc', 'recibidos', 'emitidos', 'retenciones' }: the RFC of the ledger and three days.
    def latest
      code, body = @request.call(:get, nil)
      return JSON.parse(body) if code == 200

      raise Error, code == 401 ? 'El token no abre Dineritos: debe ser uno de «Facturas del SAT»' : failure(code, body)
    end

    # :new, :known or :rejected, with what Dineritos says of the document. The bucket of
    # Dineritos fails now and then (a 502), and the same document usually goes at the next try.
    def upload(xml, tries = TRIES)
      code, body = @request.call(:post, xml)
      return Sent.new(RESULTS[code], JSON.parse(body)) if RESULTS.key?(code)
      raise Error, failure(code, body) unless code == 502 && tries > 1

      sleep @pause
      upload(xml, tries - 1)
    end

    private

    def failure(code, body) = "Dineritos respondió #{code}: #{body.to_s[0, 200]}"

    def over_http(method, body)
      response = method == :get ? http.get(@uri.path, @headers) : http.post(@uri.path, body, @headers)
      [response.code.to_i, response.body]
    rescue *NETWORK => e
      @http = nil
      raise Error, "No hubo respuesta de Dineritos (#{e.class.name.split('::').last}: #{e.message})"
    end

    # One connection for the whole run.
    def http
      @http ||= Net::HTTP.start(@uri.host, @uri.port, use_ssl: @uri.scheme == 'https', open_timeout: 20,
                                                      read_timeout: 120)
    end
  end
end
