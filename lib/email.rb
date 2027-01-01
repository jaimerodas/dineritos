# frozen_string_literal: true

require 'cgi'

module Dineritos
  # The body of an email in its two versions, from its paragraphs. A paragraph [label, url] is a button,
  # and in the plain text the label and the address. The last one is the small print.
  module Email
    FONT = "font:16px/1.5 -apple-system,'Segoe UI',Roboto,Helvetica,Arial,sans-serif"
    BUTTON = 'display:inline-block;padding:12px 20px;background:#ffc533;color:#111111;' \
             'font-weight:600;text-decoration:none'

    module_function

    # What Postmark.deliver takes.
    def body(*paragraphs)
      { text: "#{paragraphs.map { |part| part.is_a?(Array) ? part.join(":\n\n") : part }.join("\n\n")}\n",
        html: %(<div style="max-width:480px;#{FONT}">#{paragraphs[..-2].map { |part| "<p>#{html(part)}</p>" }.join}) +
          %(<p style="font-size:14px;color:#666666">#{html(paragraphs.last)}</p></div>) }
    end

    def html(part)
      return CGI.escapeHTML(part) unless part.is_a?(Array)

      label, url = part.map { |text| CGI.escapeHTML(text) }
      %(<a href="#{url}" style="#{BUTTON}">#{label}</a>)
    end
  end
end
