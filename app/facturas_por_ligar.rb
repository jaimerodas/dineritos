# frozen_string_literal: true

module Dineritos
  # "Por ligar", the third page of Facturas: the documents of a tax year that have one sure
  # transaction (CfdiCandidates.pairs), each with a ticked box, and one save for all. Under
  # them, the links that name an invoice whose payment receipt should have them, with one
  # save that moves them. Reopens App. It loads before `factura`, whose route would take
  # this path.
  #
  # The trust boundary: each save finds its rows again, under the ledger's lock, and writes
  # the ones whose box came ticked. A value of the form only chooses among them.
  class App
    get '/facturas/por-ligar' do
      years = Cfdis.years(Ledger.current.id)
      year = tax_year(years)
      found = year ? link_pairs(year).merge(moves: link_moves(year)) : {}
      erb :facturas_por_ligar, locals: { years: years, year: year, error: nil, **found }
    rescue Reports::Error => e
      status 502
      erb :facturas_por_ligar, locals: { years: years, year: year, error: e.message }
    end

    # One commit (or, in "Varios cambios", one held save) for every ticked pair. A pair that
    # the ledger no longer has, because a file changed under the page, is not written: the
    # page that follows shows what is left.
    post '/facturas/por-ligar' do
      year = tax_year(Cfdis.years(Ledger.current.id)) or halt 404
      ticked = Array(params[:pair]).grep(String)
      saving_links do
        pairs = link_pairs(year)[:pairs].select { |pair| ticked.include?(pair_value(*pair)) }
        next if pairs.empty?

        write_links(:add, pairs.map { |row, transaction| [row['uuid'], *PICK.match(transaction[:pick]).captures] })
        commit("Facturas de #{year}: #{pairs.one? ? '1 ligada' : "#{pairs.size} ligadas"} a su transacción")
      end
      redirect "/facturas/por-ligar?period=#{year}"
    end

    # One commit for every ticked move: the transaction names the receipt, and no longer
    # the invoice.
    post '/facturas/por-ligar/recibos' do
      year = tax_year(Cfdis.years(Ledger.current.id)) or halt 404
      ticked = Array(params[:move]).grep(String)
      saving_links do
        moves = link_moves(year).select { |move| ticked.include?(move[:value]) }
        next if moves.empty?

        write_links(:swap, moves.map { |move| [move[:swap], *PICK.match(move[:pick]).captures] })
        commit("Facturas de #{year}: #{moves.one? ? '1 liga pasa' : "#{moves.size} ligas pasan"} a su recibo de pago")
      end
      redirect "/facturas/por-ligar?period=#{year}"
    end

    helpers do
      # { pairs:, unlinked: }: the sure pairs of the year, and how many of its documents
      # have no link and no pair. An invoice that has a payment receipt is no pair itself:
      # its receipt is, by the day and the amount of the payment.
      def link_pairs(year)
        rows = Cfdis.list(Ledger.current.id, year).reject { |row| cfdi_links.key?(row['uuid']) }
        pairs = CfdiCandidates.pairs(CfdiPayments.unpaid(rows, payments), cfdi_links, reports: self.class.reports)
        { pairs: pairs, unlinked: CfdiPayments.left(rows, pairs, payments) }
      end

      # What the box of a pair sends: the document and the pick of its transaction.
      def pair_value(row, transaction) = "#{row['uuid']}|#{transaction[:pick]}"
    end

    helpers do
      # The links of the year that name an invoice which has a payment receipt, each as
      # { row:, link:, receipt:, pick:, swap:, value:, fits: }. `receipt` is the payment of the
      # invoice nearest to the day of the transaction, and `fits` says that the transaction
      # is the one that the receipt finds itself (CfdiCandidates.pairs). A transaction that
      # already names a receipt of the invoice is left as it is.
      def link_moves(year)
        moves = Cfdis.list(Ledger.current.id, year).flat_map { |row| invoice_moves(row) }
        found = receipt_picks(moves)
        moves.map { |move| move.merge(fits: found[move[:swap].last] == move[:pick]) }
      end

      # The moves of one invoice: each transaction that names it and none of its receipts.
      def invoice_moves(row)
        receipts = payments.select { |payment| payment['invoice'] == row['uuid'] }
        named = receipts.flat_map { |receipt| own_links.fetch(receipt['uuid'], []) }
        (own_links.fetch(row['uuid'], []) - named).filter_map { |link| link_move(row, link, receipts) }
      end

      def link_move(row, link, receipts)
        receipt = CfdiPayments.nearest(receipts, link[:date]) or return
        pick = CfdiCandidates.pick(link[:file], link[:line]) or return
        swap = [row['uuid'], receipt['uuid']]
        { row: row, link: link, receipt: receipt, pick: pick, swap: swap, value: [*swap, pick].join('|') }
      end

      # { uuid => pick }: the one transaction that the receipt of each move finds itself.
      def receipt_picks(moves)
        rows = moves.map { |move| move[:swap].last }.uniq.map { |uuid| Cfdis.find(Ledger.current.id, uuid) }
        CfdiCandidates.pairs(rows, {}, reports: self.class.reports).to_h { |row, post| [row['uuid'], post[:pick]] }
      end
    end
  end
end
