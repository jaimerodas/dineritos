# frozen_string_literal: true

require 'test_helper'

class LedgerAccountsTest < Minitest::Test
  include TestHelpers

  # An adopted ledger keeps its opens wherever it likes; the includes reach them, at any depth.
  def test_follows_every_include_of_the_ledger
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), <<~BEAN)
        include "opens.beancount"
        include "accounts/*.beancount"
        2020-01-01 open Assets:Main
      BEAN
      File.write(File.join(dir, 'opens.beancount'), "2020-01-01 open Liabilities:TDC\ninclude \"deeper.beancount\"\n")
      File.write(File.join(dir, 'deeper.beancount'), "2020-01-01 open Assets:Deeper\n")
      FileUtils.mkdir_p(File.join(dir, 'accounts'))
      File.write(File.join(dir, 'accounts', 'x.beancount'), "2020-01-01 open Assets:Glob\n")

      assert_equal %w[Assets:Deeper Assets:Glob Assets:Main Liabilities:TDC], Dineritos::LedgerAccounts.active
    end
  end

  # The payee lists of the edit dialog and Revisar: each payee once, the most used first, from
  # every file the ledger reads. A header with only a narration, or an empty payee, gives none.
  def test_payees_most_used_first_unescaped_from_every_file
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), <<~BEAN)
        include "accounts/*.beancount"
        2020-01-01 open Assets:Main
        2020-01-02 * "Plata" "Inversión"
        2020-01-03 * "Solo narración"
        2020-01-04 * "" "Sin payee"
      BEAN
      FileUtils.mkdir_p(File.join(dir, 'accounts'))
      File.write(File.join(dir, 'accounts', 'x.beancount'), <<~BEAN)
        2020-01-05 ! "Uber" "Viaje" #trabajo
        2020-01-06 * "Uber" "Uber Eats"
        2020-01-07 txn "Rest \\"El Fogón\\"" "Cena"
      BEAN

      assert_equal ['Uber', 'Plata', 'Rest "El Fogón"'], Dineritos::LedgerAccounts.payees
    end
  end

  # An account of lots is bought at a cost, which an amount and a total do not say.
  def test_currencies_has_the_accounts_that_take_only_one
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), <<~BEAN)
        2020-01-01 open Assets:Free
        2020-01-01 open Assets:Meta USD
        2020-01-01 open Assets:Two USD,MXN
        2020-01-01 open Assets:Three USD, MXN
        2020-01-01 open Assets:Lots VOO "FIFO"
        2020-01-01 open Assets:Note  MXN ; pesos
      BEAN

      assert_equal({ 'Assets:Meta' => 'USD', 'Assets:Note' => 'MXN' }, Dineritos::LedgerAccounts.currencies)
    end
  end

  # The editors still open on a ledger that LedgerFiles refuses, so the badge can say why.
  def test_an_unsafe_ledger_has_no_accounts
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), %(2020-01-01 open Assets:Main\ninclude "/etc/hosts"\n))

      assert_empty Dineritos::LedgerAccounts.active
    end
  end

  # What the autocomplete offers: an account a rule names but no `open` line opens, or one
  # that is closed, would fail the ledger check the moment a posting used it.
  def test_active_leaves_out_accounts_only_a_rule_names_and_closed_ones
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), <<~BEAN)
        2020-01-01 open Assets:Bank
        2020-01-01 open Liabilities:OldCard
        2024-06-30 close Liabilities:OldCard
      BEAN
      FileUtils.mkdir_p(File.join(dir, 'config', 'rules'))
      File.write(File.join(dir, 'config', 'rules', 'Bank.yaml'), "include:\n  BOOK: { account: Expenses:Books }\n")

      assert_equal %w[Assets:Bank], Dineritos::LedgerAccounts.active
    end
  end

  # What an account field can still open: a name that Beancount takes and that the ledger never opened.
  def test_only_a_valid_name_that_was_never_opened_can_be_opened
    with_ledger_dir do |dir|
      File.write(File.join(dir, 'main.beancount'), <<~BEAN)
        2020-01-01 open Assets:Main
        2020-01-01 open Assets:Old
        2021-03-01 close Assets:Old
      BEAN
      accounts = Dineritos::LedgerAccounts

      assert_equal({ 'Assets:Old' => '2021-03-01' }, accounts.closed)
      assert_equal %w[Assets:Main], accounts.active
      assert accounts.openable?('Assets:Accounts-Receivable:Amex')
      refute accounts.openable?('Assets:Main')
      refute accounts.openable?('Assets:Old')
      refute accounts.openable?('assets:main')
      refute accounts.openable?('Savings:Main')
      refute accounts.openable?("Assets:New\n2020-01-01 open Assets:Other")
    end
  end

  def test_the_messages_of_an_account_that_cannot_take_a_posting
    assert_equal 'No existe la cuenta Assets:New', Dineritos::LedgerAccounts.missing('Assets:New')
    assert_equal 'La cuenta Assets:Old se cerró el 2021-03-01',
                 Dineritos::LedgerAccounts.closed_on('Assets:Old', '2021-03-01')
  end
end
