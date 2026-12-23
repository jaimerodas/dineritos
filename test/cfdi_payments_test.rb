# frozen_string_literal: true

require 'test_helper'

# The payment receipts and the invoices that they pay. The fixture `pago` pays 499.00 of
# `ingreso` (document 1) and nothing of a document that the ledger does not have.
class CfdiPaymentsTest < Minitest::Test
  include TestHelpers

  Payments = Dineritos::CfdiPayments
  OTHER = 'bbbbbbbb-0000-4000-8000-000000000099'

  def setup
    enter_db_ledger
    Dineritos::Ledger.update('test', rfc: 'PEPJ800101AB1')
    Dineritos::Ledger.current = Dineritos::Ledger.find('test')
    @pdfs = Dineritos::LocalPdfs.new(File.join(ENV.fetch('DATA_DIR'), 'bucket'))
    %w[ingreso pago].each { |name| Dineritos::Cfdis.store(File.binread(fixture_path("cfdi/#{name}.xml")), pdfs: @pdfs) }
  end

  def teardown = leave_test_ledger

  def uuid(number) = "aaaaaaaa-0000-4000-8000-00000000000#{number}"

  def test_all_gives_each_invoice_that_a_receipt_pays
    assert_equal [[uuid(5), '2025-05-02', '03', 499_000_000, 'MXN', uuid(1), 499_000_000],
                  [uuid(5), '2025-05-02', '03', 499_000_000, 'MXN', OTHER, 0]], Payments.all('test').map(&:values)
    Dineritos::DB.execute("UPDATE cfdis SET status = 'cancelado' WHERE uuid = ?", uuid(5))

    assert_empty Payments.all('test')
  end

  # A transaction that names the receipt is one of each of its invoices, and one that names
  # an invoice is one of its receipts. A second invoice of the receipt gets nothing from the first.
  def test_an_invoice_and_its_receipts_share_their_links
    early = { file: 'a.beancount', line: 1, date: '2025-05-01', text: 'Antes' }
    late = { file: 'a.beancount', line: 9, date: '2025-05-02', text: 'Pago' }
    payments = Payments.all('test')

    assert_equal({ uuid(5) => [late], uuid(1) => [late], OTHER => [late] },
                 Payments.share({ uuid(5) => [late] }, payments))
    assert_equal({ uuid(1) => [early], uuid(5) => [early] }, Payments.share({ uuid(1) => [early] }, payments))
    assert_equal({ uuid(1) => [early, late], uuid(5) => [early, late], OTHER => [late], 'x' => [late] },
                 Payments.share({ uuid(5) => [late], uuid(1) => [early], 'x' => [late] }, payments))
  end

  # A receipt from before the rows kept the payment: its row and its lines come from its XML
  # in the bucket, once.
  def test_reread_fills_the_receipts_of_before
    Dineritos::DB.execute("UPDATE cfdis SET total = 0, currency = 'XXX', paid_on = NULL, payment_form = NULL " \
                          "WHERE type = 'P'")
    Dineritos::DB.execute("DELETE FROM cfdi_lines WHERE kind = 'pagado'")

    assert_equal 1, Payments.reread('test', pdfs: @pdfs)
    assert_equal [499_000_000, 'MXN', '2025-05-02', '03'],
                 Dineritos::Cfdis.find('test', uuid(5)).values_at('total', 'currency', 'paid_on', 'payment_form')
    assert_equal([uuid(1), OTHER], Payments.all('test').map { |row| row['invoice'] })
    kinds = Dineritos::DB.execute('SELECT kind FROM cfdi_lines WHERE uuid = ? ORDER BY position', uuid(5))

    assert_equal(%w[concepto pagado pagado], kinds.map { |row| row['kind'] })
    assert_equal 0, Payments.reread('test', pdfs: @pdfs)
  end
end
