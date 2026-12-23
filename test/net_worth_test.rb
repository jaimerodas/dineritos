# frozen_string_literal: true

require 'test_helper'

class NetWorthTest < Minitest::Test
  include TestHelpers

  NetWorth = Frijolero::NetWorth

  def setup
    dir = enter_test_ledger
    File.write(File.join(dir, 'config', 'accounts.yaml'), <<~YAML)
      Banco:
        beancount_account: "Assets:Banco"
      Multi:
        beancount_account: "Assets:Plata:Cuenta"
        accounts:
          Ahorro: "Assets:Plata:Ahorro"
      Casa de bolsa:
        beancount_account: "Assets:Investments:Bolsa"
      Vieja:
        beancount_account: "Assets:Vieja"
        closed: true
    YAML
  end

  def teardown = leave_test_ledger

  def snapshot(amounts) = amounts.transform_values { |n| { 'MXN' => BigDecimal(n.to_s) } }

  def level(*snapshots, slug: nil, root: nil) = NetWorth.new(snapshots.map { |s| snapshot(s) }, slug, root)

  def values(worth) = worth.bands.to_h { |band| [band.name, band.values.map(&:to_i)] }

  # In its first month a ledger has only some of its accounts, and the rest look like growth.
  def test_dates_are_the_ends_of_the_closed_months_after_the_first_and_today
    dates = NetWorth.dates(Date.new(2024, 12, 1), Date.new(2025, 3, 10))

    assert_equal [Date.new(2025, 1, 31), Date.new(2025, 2, 28), Date.new(2025, 3, 10)], dates
  end

  def test_a_ledger_in_its_first_month_has_today_alone
    assert_equal [Date.new(2026, 1, 31)], NetWorth.dates(Date.new(2026, 1, 5), Date.new(2026, 1, 31))
  end

  def test_today_is_there_once_on_the_last_day_of_a_month
    dates = NetWorth.dates(Date.new(2025, 12, 31), Date.new(2026, 2, 28))

    assert_equal [Date.new(2026, 1, 31), Date.new(2026, 2, 28)], dates
  end

  # A transaction of the year 1026 is a typo, and each date is a query.
  def test_the_dates_go_back_ten_years_at_most
    dates = NetWorth.dates(Date.new(1026, 3, 1), Date.new(2026, 2, 10))

    assert_equal Date.new(2016, 2, 29), dates.first
    assert_equal 121, dates.size
  end

  def test_each_account_goes_to_one_group
    worth = level({ 'Assets:Banco' => 1, 'Assets:Plata:Ahorro' => 2, 'Assets:Vieja' => 4, 'Assets:Bancote' => 5000,
                    'Assets:Investments:Bolsa:VOO' => 100, 'Assets:Property:Casa' => 1000, 'Assets:Auto' => 500,
                    'Assets:Transfers' => 20, 'Assets:Accounts-Receivable:Ana' => 30, 'Liabilities:Tarjeta' => -40 })

    assert_equal({ 'Bienes' => [6500], 'Inversiones' => [100], 'Otros' => [50], 'Efectivo' => [7], 'Deudas' => [-40] },
                 values(worth))
    assert_equal 6617, worth.total
  end

  def test_the_order_is_what_is_there_then_the_debts_then_what_is_at_zero
    before = { 'Liabilities:A' => -900, 'Liabilities:B' => -1, 'Liabilities:C' => -1, 'Liabilities:D' => 0 }
    worth = level(before, before.merge('Liabilities:A' => 0, 'Liabilities:B' => -5, 'Liabilities:C' => 3),
                  slug: 'deudas')

    assert_equal %w[C B A], worth.bands.map(&:name), 'D was always zero'
  end

  def test_a_level_shows_the_accounts_right_under_it_and_adds_up_to_its_band
    snapshots = [{ 'Assets:Investments:Bolsa' => 1, 'Assets:Investments:Bolsa:VOO' => 10,
                   'Assets:Investments:Bolsa:VT:Lote' => 5, 'Assets:Investments:Bolsaza' => 7, 'Assets:Banco' => 99 }]

    assert_equal({ 'Bolsa' => [16], 'Bolsaza' => [7] }, values(level(*snapshots, slug: 'inversiones')))
    inner = level(*snapshots, slug: 'inversiones', root: 'Assets:Investments:Bolsa')

    assert_equal %w[VOO VT Assets:Investments:Bolsa], inner.bands.map(&:name)
    assert_equal 16, inner.total
  end

  def test_an_account_that_opens_later_moves_no_color
    before = { 'Assets:Investments:Bolsa' => 1, 'Assets:Investments:Fondo' => 2 }
    after = before.merge('Assets:Investments:Aaa' => 50)
    slots = ->(*snapshots) { level(*snapshots, slug: 'inversiones').bands.to_h { |band| [band.name, band.slot] } }

    assert_equal({ 'Fondo' => 1, 'Bolsa' => 0 }, slots.call(before))
    assert_equal({ 'Aaa' => 2, 'Fondo' => 1, 'Bolsa' => 0 }, slots.call(before, after))
  end

  def test_what_has_no_price_in_pesos_in_any_month_is_named
    bought = { 'Assets:Investments:Bolsa' => { 'MXN' => BigDecimal('5'), 'XYZ' => BigDecimal('3') },
               'Assets:Banco' => { 'USD' => BigDecimal('1') } }
    priced = { 'Assets:Investments:Bolsa' => { 'MXN' => BigDecimal('65') } }

    assert_equal %w[USD XYZ], NetWorth.new([bought, priced]).unpriced
    assert_equal %w[XYZ], NetWorth.new([bought, priced], 'inversiones').unpriced
    assert_empty NetWorth.new([priced]).unpriced
  end

  def test_no_snapshots_are_no_bands
    worth = NetWorth.new([])

    assert_empty worth.bands
    assert_equal 0, worth.total
    assert_empty worth.unpriced
  end
end
