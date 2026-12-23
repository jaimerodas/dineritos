# frozen_string_literal: true

require 'test_helper'

# The link of a transaction to its tax documents is a line of the ledger, and the way back is a scan.
class CfdiLinksTest < Minitest::Test
  include TestHelpers

  ONE = 'aaaaaaaa-0000-4000-8000-000000000001'
  TWO = 'aaaaaaaa-0000-4000-8000-000000000002'
  THREE = 'aaaaaaaa-0000-4000-8000-000000000003'

  def setup
    @dir = enter_test_ledger
    File.write(File.join(@dir, 'main.beancount'), <<~BEAN)
      2026-01-01 open Assets:Bank
      include "accounts/AMEX/AMEX 2610.beancount"

      2026-10-21 * "Patrón" "Finiquito"
        cfdi: "#{TWO} #{THREE.upcase}"
        Assets:Bank  100.00 MXN
        Income:Salary
    BEAN
    FileUtils.mkdir_p(File.join(@dir, 'accounts', 'AMEX'))
    File.write(File.join(@dir, 'accounts', 'AMEX', 'AMEX 2610.beancount'), <<~BEAN)
      2026-10-04 * "Sin factura"
        Liabilities:Amex  -1.00 MXN
        Expenses:FIXME

      2026-10-05 ! "Amazon" "Jabón"
        source_desc: "AMAZON MX"
        cfdi: "#{ONE}"
        Liabilities:Amex  -205.50 MXN
        Expenses:Home
    BEAN
  end

  def teardown = leave_test_ledger

  def test_each_document_leads_to_the_transactions_that_name_it
    links = Dineritos::CfdiLinks.all
    amazon = { file: 'accounts/AMEX/AMEX 2610.beancount', line: 5, date: '2026-10-05', text: 'Amazon: Jabón' }

    assert_equal [amazon], links[ONE]
    assert_equal [{ file: 'main.beancount', line: 4, date: '2026-10-21', text: 'Patrón: Finiquito' }], links[TWO]
    assert_equal links[TWO], links[THREE], 'one transaction can name several documents, in any case'
    assert_equal 3, links.size
  end

  # Two payments of one invoice: each transaction names it, and they come in the order of their dates.
  def test_a_document_that_two_transactions_name_leads_to_both
    File.write(File.join(@dir, 'main.beancount'), <<~BEAN, mode: 'a')

      2026-09-30 * "Anticipo"
        cfdi: "#{ONE} #{ONE}"
        Assets:Bank  -50.00 MXN
        Expenses:Home
    BEAN

    links = Dineritos::CfdiLinks.all[ONE]

    assert_equal(%w[2026-09-30 2026-10-05], links.map { |link| link[:date] })
    assert_equal 'Anticipo', links.first[:text]
  end

  def test_the_uuids_of_a_value_are_in_lower_case_and_once_each
    assert_equal [ONE, TWO], Dineritos::CfdiLinks.uuids("#{ONE.upcase}  #{TWO} #{ONE}")
    assert_empty Dineritos::CfdiLinks.uuids(nil)
    assert_empty Dineritos::CfdiLinks.uuids('una factura')
  end

  def test_a_ledger_without_a_main_file_has_no_links
    File.delete(File.join(@dir, 'main.beancount'))

    assert_empty Dineritos::CfdiLinks.all
  end
  A = 'aaaaaaaa-0000-4000-8000-000000000001'
  B = 'aaaaaaaa-0000-4000-8000-000000000002'
  TXN = %(2025-03-11 * "Tienda" "Jabón"\n  Liabilities:BBVA  -1,044.00 MXN\n  Expenses:Home\n)

  # A new link is a line under the header, with the indent of the transaction.
  def test_add_writes_the_line_under_the_header
    assert_equal TXN.sub("\n", %(\n  cfdi: "#{A}"\n)), Dineritos::CfdiLinks.add(TXN, A)
    tabbed = %(2025-03-11 * "T"\r\n\tAssets:A  1 MXN\r\n)

    assert_equal %(2025-03-11 * "T"\r\n\tcfdi: "#{A}"\r\n\tAssets:A  1 MXN\r\n), Dineritos::CfdiLinks.add(tabbed, A),
                 'its indent and its line ends'
  end

  # A second document goes into the line that the transaction has, after a space, and once.
  def test_add_extends_the_line_that_the_transaction_has
    linked = Dineritos::CfdiLinks.add(TXN, A)
    both = Dineritos::CfdiLinks.add(linked, B)

    assert_includes both, %(\n  cfdi: "#{A} #{B}"\n  Liabilities:BBVA)
    assert_equal both, Dineritos::CfdiLinks.add(both, B)
    assert_equal 1, both.scan('cfdi:').size
  end

  # Without its last UUID, the line goes away, and the transaction reads as before.
  def test_remove_takes_the_uuid_out_and_then_the_line
    both = Dineritos::CfdiLinks.add(Dineritos::CfdiLinks.add(TXN, A), B)

    assert_includes Dineritos::CfdiLinks.remove(both, A), %(\n  cfdi: "#{B}"\n)
    assert_equal TXN, Dineritos::CfdiLinks.remove(Dineritos::CfdiLinks.remove(both, A), B)
    assert_equal TXN, Dineritos::CfdiLinks.remove(TXN, A), 'nothing to remove'
  end
end
