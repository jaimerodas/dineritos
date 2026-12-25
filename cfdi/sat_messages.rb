# frozen_string_literal: true

require 'digest'

module CfdiCli
  # The messages of the SAT's Descarga Masiva service, signed with an e.firma.
  #
  # The SAT checks a signature over the canonical form of a part of the message. Each
  # message here is written already in the form that the SAT accepted from satcfdi, a
  # Python library: test/cfdi/sat_messages_test.rb compares them with what that library
  # makes, byte for byte. So change nothing here by taste: not the
  # order of the attributes, not a prefix, not a space.
  module SatMessages
    DES = 'http://DescargaMasivaTerceros.sat.gob.mx'
    SOAP = 'http://schemas.xmlsoap.org/soap/envelope/'
    DSIG = 'http://www.w3.org/2000/09/xmldsig#'
    WSS = 'http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss'
    C14N = 'http://www.w3.org/2001/10/xml-exc-c14n#'
    X509 = "#{WSS}-x509-token-profile-1.0#X509v3".freeze
    UTILITY = "#{WSS}-wssecurity-utility-1.0.xsd".freeze

    INFO = ['<ds:SignedInfo>',
            '<ds:CanonicalizationMethod Algorithm="http://www.w3.org/TR/2001/REC-xml-c14n-20010315"/>',
            %(<ds:SignatureMethod Algorithm="#{DSIG}rsa-sha1"/><ds:Reference URI=""><ds:Transforms>),
            %(<ds:Transform Algorithm="#{DSIG}enveloped-signature"/></ds:Transforms>),
            %(<ds:DigestMethod Algorithm="#{DSIG}sha1"/><ds:DigestValue>%s</ds:DigestValue>),
            '</ds:Reference></ds:SignedInfo>'].join.freeze
    SIGNATURE = [%(<ds:Signature xmlns:ds="#{DSIG}">%<info>s<ds:SignatureValue>%<value>s</ds:SignatureValue>),
                 '<ds:KeyInfo><ds:X509Data><ds:X509IssuerSerial><ds:X509IssuerName>%<issuer>s</ds:X509IssuerName>',
                 '<ds:X509SerialNumber>%<serial>s</ds:X509SerialNumber></ds:X509IssuerSerial>',
                 '<ds:X509Certificate>%<certificate>s</ds:X509Certificate></ds:X509Data></ds:KeyInfo>',
                 '</ds:Signature>'].join.freeze

    AUTH_INFO = [%(<SignedInfo><CanonicalizationMethod Algorithm="#{C14N}"/>),
                 %(<SignatureMethod Algorithm="#{DSIG}rsa-sha1"/><Reference URI="#_0"><Transforms>),
                 %(<Transform Algorithm="#{C14N}"/></Transforms><DigestMethod Algorithm="#{DSIG}sha1"/>),
                 '<DigestValue>%s</DigestValue></Reference></SignedInfo>'].join.freeze
    AUTH = [%(<s:Envelope xmlns:s="#{SOAP}" xmlns:o="#{WSS}-wssecurity-secext-1.0.xsd" ),
            %(xmlns:u="#{UTILITY}"><s:Header><o:Security s:mustUnderstand="1">%<stamp>s),
            %(<o:BinarySecurityToken u:Id="BinarySecurityToken" ValueType="#{X509}" ),
            %(EncodingType="#{WSS}-soap-message-security-1.0#Base64Binary">%<certificate>s</o:BinarySecurityToken>),
            %(<Signature xmlns="#{DSIG}">%<info>s<SignatureValue>%<value>s</SignatureValue><KeyInfo>),
            %(<o:SecurityTokenReference><o:Reference ValueType="#{X509}" URI="#BinarySecurityToken"/>),
            '</o:SecurityTokenReference></KeyInfo></Signature></o:Security></s:Header><s:Body>',
            '<Autentica xmlns="http://DescargaMasivaTerceros.gob.mx"/></s:Body></s:Envelope>'].join.freeze

    module_function

    # The sign-in: a time stamp of five minutes, signed. The answer is the token of the
    # other messages.
    def authentication(efirma, now = Time.now)
      created, expires = [now, now + 300].map { |time| time.utc.strftime('%Y-%m-%dT%H:%M:%S.%6NZ') }
      stamp = "<u:Created>#{created}</u:Created><u:Expires>#{expires}</u:Expires></u:Timestamp>"
      info = format(AUTH_INFO, digest(%(<u:Timestamp xmlns:u="#{UTILITY}" u:Id="_0">#{stamp})))
      value = efirma.sign(canonical(info).sub('<SignedInfo', %(<SignedInfo xmlns="#{DSIG}")))
      format(AUTH, stamp: %(<u:Timestamp u:Id="_0">#{stamp}), certificate: efirma.certificate, info: info,
                   value: value)
    end

    # One operation of the service: <des:operation><des:node attributes/></des:operation>,
    # with the signature inside the node. `attributes` go in the order given.
    def request(efirma, operation, node, attributes)
      write = ->(pairs) { pairs.map { |name, value| %( #{name}="#{escape(value)}") }.join }
      spaces = %(xmlns:des="#{DES}" xmlns:s="#{SOAP}")
      signed = "<des:#{operation} #{spaces}><des:#{node}#{write.call(attributes.sort)}></des:#{node}>" \
               "</des:#{operation}>"
      "<s:Envelope #{spaces}><s:Header/><s:Body><des:#{operation}><des:#{node}#{write.call(attributes)}>" \
        "#{signature(efirma, signed)}</des:#{node}></des:#{operation}></s:Body></s:Envelope>"
    end

    def signature(efirma, signed)
      info = format(INFO, digest(signed))
      value = efirma.sign(canonical(info).sub('<ds:SignedInfo', %(<ds:SignedInfo xmlns:ds="#{DSIG}")))
      format(SIGNATURE, info: info, value: value, issuer: escape(efirma.issuer), serial: efirma.serial,
                        certificate: efirma.certificate)
    end

    def digest(text) = [Digest::SHA1.digest(text)].pack('m0')

    # The canonical form writes an empty element as a pair of tags.
    def canonical(xml) = xml.gsub(%r{<([\w:]+)([^<>]*)/>}, '<\1\2></\1>')

    def escape(text) = text.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
  end
end
