# frozen_string_literal: true

require 'rqrcode_core'

module Dineritos
  # The printed representation of one tax document, /facturas/<uuid>/impresa: the document
  # in full with its seals and its QR code, which the browser prints or saves as a PDF.
  # Reopens App.
  class App
    QUIET = 4 # the margin of a QR code, in modules

    # When the bucket or the file fails, the page of the document says so.
    get '/facturas/:uuid/impresa' do
      row = document
      detail = CfdiDetail.read(self.class.s3.get(Config.cfdi_key(row['uuid'])))
      erb :factura_impresa, locals: { row: row, detail: detail }
    rescue S3::Error, CfdiDocument::Invalid
      redirect "/facturas/#{row['uuid']}"
    end

    helpers do
      # A QR code as an SVG: one square for each dark module, in one path.
      def qr_svg(text)
        code = RQRCodeCore::QRCode.new(text, level: :m)
        size = code.module_count + (2 * QUIET)
        squares = code.modules.each_with_index.flat_map do |line, y|
          line.each_index.select { |x| line[x] }.map { |x| "M#{x + QUIET} #{y + QUIET}h1v1h-1z" }
        end
        %(<svg class="qr" viewBox="0 0 #{size} #{size}" role="img" aria-label="Código QR: la verificación en el SAT" ) +
          %(shape-rendering="crispEdges"><path d="#{squares.join}"/></svg>)
      end

      # What the document is, on paper: without the side of the person.
      def printed_kind(row) = document_kind(row).sub(/ (?:emitid|recibid)[oa]\z/, '')
    end
  end
end
