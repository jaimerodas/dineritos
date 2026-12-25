# frozen_string_literal: true

module Dineritos
  # The links of one tax document with the transactions of the ledger, from the page of
  # the document: POST /facturas/<uuid>/ligar writes the document in the `cfdi:` line of
  # each transaction that the person ticked, and /desligar takes it out. Reopens App.
  #
  # The trust boundary: the UUID is the one of the URL, after the `document` helper. A
  # `pick` of the form names a file and a line, which LedgerEdit checks, and a digest of
  # the transaction as the page showed it. No value of the form becomes a link.
  class App
    PICK = /\A(.+)\|(\d+)\|(\h+)\z/
    LINK_CHANGES = { 'ligar' => :add, 'desligar' => :remove }.freeze
    # The answer to each failure of a save of links: plain text, as in the editors.
    LINK_ERRORS = {
      LedgerEdit::NotFound => [404, 'No existe esa transacción'],
      LedgerEdit::Stale => [409, 'El ledger cambió desde que abriste la página. Recárgala e intenta otra vez.'],
      LedgerEdit::Invalid => [422, "El ledger no valida con esa liga, y quedó como estaba:\n%s"],
      Reports::Error => [502, 'No se pudo validar el ledger: %s'],
      LedgerRepo::Error => [502, 'Guardado en el servidor, pero no se pudo subir: %s']
    }.freeze
    # Each transaction of a save is a LedgerEdit without a check: the save has one for all.
    UNCHECKED = Struct.new(:check).new([])

    # One save is one commit (or, in "Varios cambios", one held save). Then the page of the
    # document, with the filters of the list that it came from.
    post '/facturas/:uuid/:change' do
      change = LINK_CHANGES[params[:change]] or pass
      row = document
      picks = Array(params[:pick]).grep(String).filter_map { |pick| PICK.match(pick)&.captures }
      saving_links do
        next if picks.empty?

        linked = write_links(change, picks.map { |pick| [row['uuid'], *pick] })
        commit("Factura de #{other_party(row)}: #{change == :add ? 'ligada a' : 'sin la liga a'} #{linked.join(', ')}")
      end
      redirect "/facturas/#{row['uuid']}#{"?#{Rack::Utils.build_query(list_keep)}" unless list_keep.empty?}"
    end

    helpers do
      # Runs a save of links under the ledger's lock, when it has something to write, and
      # answers its failure. The ledger is then as it was, but for a 502 of git.
      def saving_links(&)
        Ledger.lock(&)
      rescue *LINK_ERRORS.keys => e
        code, text = LINK_ERRORS.find { |error, _| e.is_a?(error) }.last
        halt code, text.sub('%s') { e.message }
      end

      # Writes each link, [uuid, file, line, digest], and gives each transaction as its date
      # and its words. The last transaction of a file goes first, so a new line moves no
      # other link. The ledger has one check for all, and a failure puts every file back.
      def write_links(change, links)
        edits = links.sort_by { |_, file, line, _| [file, -line.to_i] }.map do |uuid, file, line, digest|
          [LedgerEdit.new(file: file, line: line, checker: UNCHECKED), digest, uuid]
        end
        restoring(edits.map { |edit, *| edit.path }) do
          LedgerEdit.checked(self.class.reports) { edits.map { |edit| write_link(change, *edit) } }
        end
      end

      # Stale when the transaction no longer reads as the page showed it.
      def write_link(change, edit, digest, uuid)
        text = edit.block[:text]
        raise LedgerEdit::Stale unless text.match?(CfdiLinks::HEADER) && CfdiCandidates.digest(text) == digest

        edit.save(original: text, edited: CfdiLinks.public_send(change, text, uuid))
        header = Beancount::Header.parse(text.lines.first)
        "#{text[0, 10]} #{[header&.payee, header&.narration].compact.join(': ')}"
      end
    end

    helpers do
      # Runs the block, and puts each file back as it was when the block raises.
      def restoring(paths)
        before = paths.to_h { |path| [path, File.read(path)] }
        yield
      rescue StandardError
        before&.each { |path, text| File.write(path, text) }
        raise
      end

      # The candidates of the page (CfdiCandidates). None when rledger fails: the page of a
      # document does not depend on the state of the ledger.
      def link_candidates(row, links, search)
        CfdiCandidates.of(row, links, reports: self.class.reports, search: search)
      rescue Reports::Error
        []
      end
    end
  end
end
