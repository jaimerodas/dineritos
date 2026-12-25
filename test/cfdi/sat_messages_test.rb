# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../cfdi/efirma'
require_relative '../../cfdi/sat_messages'

# The messages must be, byte for byte, the ones of satcfdi 26.12.1: a library whose
# messages the SAT accepts. test/fixtures/sat/reference.py made each .xml here with that
# library and the throwaway key of the same folder. An RSA-SHA1 signature has one value for
# one text and one key, so an equal message is an equal signature.
class SatMessagesTest < Minitest::Test
  include CfdiCli

  FIXTURES = File.expand_path('../fixtures/sat', __dir__)
  RFC = 'PEPJ800101AB1'
  PERIOD = { 'FechaFinal' => '2026-12-09T23:59:59', 'FechaInicial' => '2026-12-01T00:00:00' }.freeze

  def efirma
    @efirma ||= Efirma.new(File.binread("#{FIXTURES}/efirma.cer"), File.binread("#{FIXTURES}/efirma.key"),
                           'secreto-de-prueba')
  end

  def reference(name) = File.read("#{FIXTURES}/#{name}.xml")

  def test_the_sign_in_is_the_one_of_the_reference
    now = Time.utc(2026, 12, 10, 18, 30, 15, 123_456)

    assert_equal reference('autentica'), SatMessages.authentication(efirma, now)
  end

  def test_each_request_is_the_one_of_the_reference
    received = PERIOD.merge('RfcReceptor' => RFC, 'RfcSolicitante' => RFC)
    { 'recibidos' => ['SolicitaDescargaRecibidos', 'solicitud',
                      received.merge('TipoSolicitud' => 'CFDI', 'EstadoComprobante' => 'Vigente')],
      'metadata' => ['SolicitaDescargaRecibidos', 'solicitud', received.merge('TipoSolicitud' => 'Metadata')],
      'emitidos' => ['SolicitaDescargaEmitidos', 'solicitud',
                     PERIOD.merge('RfcEmisor' => RFC, 'RfcSolicitante' => RFC, 'TipoSolicitud' => 'CFDI',
                                  'EstadoComprobante' => 'Vigente')],
      'verifica' => ['VerificaSolicitudDescarga', 'solicitud',
                     { 'RfcSolicitante' => RFC, 'IdSolicitud' => 'aaaaaaaa-1111-4222-8333-444444444444' }],
      'descarga' => ['PeticionDescargaMasivaTercerosEntrada', 'peticionDescarga',
                     { 'RfcSolicitante' => RFC, 'IdPaquete' => 'AAAAAAAA-1111-4222-8333-444444444444_01' }] }
      .each { |name, arguments| assert_equal reference(name), SatMessages.request(efirma, *arguments), name }
  end

  def test_the_efirma_says_whose_it_is
    assert_equal RFC, efirma.rfc
    assert_equal 'PERSONA DE EJEMPLO', efirma.name
    assert_equal 2036, efirma.expires.year
  end

  def test_a_wrong_password_a_wrong_file_and_a_key_of_another_certificate_say_so
    cer, key = %w[cer key].map { |ext| File.binread("#{FIXTURES}/efirma.#{ext}") }
    other = OpenSSL::PKey::RSA.new(2048).private_to_der

    assert_equal 'La contraseña no abre la llave (.key)', assert_raises(Efirma::Invalid) {
      Efirma.new(cer, key, 'x')
    }.message
    assert_equal 'La contraseña no abre la llave (.key)', assert_raises(Efirma::Invalid) {
      Efirma.new(cer, key, nil)
    }.message
    assert_equal 'El .cer no es un certificado', assert_raises(Efirma::Invalid) { Efirma.new('hola', key, 'x') }.message
    assert_includes assert_raises(Efirma::Invalid) { Efirma.new(cer, other, '') }.message, 'no es la de ese certificado'
  end
end
