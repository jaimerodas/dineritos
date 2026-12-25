---
paths:
  - "app/net_worth.rb"
  - "lib/net_worth.rb"
  - "app/views/net_worth.erb"
  - "public/charts.js"
  - "test/net_worth_test.rb"
  - "test/app/net_worth_test.rb"
---

# Patrimonio (`/patrimonio`, `app/net_worth.rb`, `lib/net_worth.rb`)

The Resumen of Balance general: stacked bars of what the person has and owes, month by month, and under them one row for each band. "Patrimonio" is only a name in the code: the page never says it.

- Everything comes from the ledger. Do not propose balances typed by hand, or the import of old history.
- The dates are the last day of each closed month, and today. The first month of the ledger is left out, because only some accounts are in it. It goes back ten years at most, because each date is a query.
- The total of a date is the "Patrimonio neto" of Balance general on that day.
- The page has no period control of its own, but it takes `?period=`, opens on the month where it ends (`picked_month`), and passes it on, so the reports keep the period between them.
- `App.kept` keeps one answer per ledger. Its key is the list of `LedgerFiles.all` with their times, so each request also checks that the ledger is safe. Do not use the stamp of `ledger_errors`, which sees only `.beancount` files.

The levels:

- `/patrimonio` shows the groups, `/patrimonio/<group>` the accounts under one, and `?account=` goes further down. A band with one account opens its journal.
- `account` only filters names that the ledger has, and it never reaches a query.
- The groups are in `NetWorth#group`. Efectivo is each account with a statement, and Bienes is what is left.
- An amount with no price in MXN is in no band. A line under the list names each such currency.

The chart (`worth` in `charts.js`):

- The chart and the list have one scale for every month and window, so a length always means the same.
- One month is always picked. It goes along to the next level and to Tabla, but the links of the menu keep the period of the page, because pointing at a month is not a choice of period.
- A box takes Bienes out of the bars, the list, the total and the scales. The month then says "sin bienes". Nothing remembers the box.
- A band has a part over zero and one under it, for a debt that is overpaid for a month.
- The colors are d3's `interpolateTurbo` from 5% to 100%, in even steps over the bands, the same in both schemes. Bienes keeps its step when its box is cleared.
- No text goes on the bars, because it is hard to read there. A date is a month and a year, never a day.
- On a touch screen, a finger on the chart picks the month, and only the rows open a level.
