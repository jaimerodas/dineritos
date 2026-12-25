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

What the person has and owes, month by month: a chart of stacked bars, and under it one row for each band. It is the Resumen of Balance general, the view that the menu opens (the user asked, December 2026), and it has its own path. The page never says "Patrimonio" for it: that is only its name in the code and here. A level under it has its way back under the title. It has no choice of year, quarter or month, because a balance is one day. It takes `?period=` all the same, and opens on the month where that period ends (`picked_month`), so the menu and the tabs keep the period between the reports. The first page says the total of today in words, with no chart (the user chose words, December 2026).

- The dates are the last day of each closed month after the month of the first transaction, and today. The first month is left out because only some accounts are in the ledger then, and the rest look like growth (the user asked, December 2026). It goes back ten years at most, because each date is a query and a typo in a year would ask for thousands. Each date is one `Reports.worth`. The total of a date is the "Patrimonio neto" of Balance general on that day (checked for each month of the user's ledger in December 2026).
- Everything comes from the ledger. The user does not want balances typed by hand, nor the history of the first Dineritos (the Rails app that this one replaced, repo `dineritos-rails`) in here.
- `App.kept` keeps the months in memory, and the figures of the first page, one answer per ledger, because a query takes 85 ms on the droplet. The key is the list of files from `LedgerFiles.all` with their times, not the stamp of `ledger_errors`, which sees only `.beancount` files. So each request also checks that the ledger is safe before it shows a kept answer.

The levels:

- `/patrimonio` shows the groups. `/patrimonio/<group>` shows the accounts right under the root of the group, and `?account=` goes further down. Each level is a page, so the back button closes it. A band with one account opens its journal.
- `account` only filters names that the ledger already has, and one that is not in the group is 404. It never reaches a query.
- `NetWorth#group`: Deudas is `Liabilities`. Inversiones is `Assets:Investments`. Otros is `Assets:Accounts-Receivable` and `Assets:Transfers`. Efectivo is what has a statement in `accounts.yaml`, closed accounts included. Bienes is the rest: property and cars.
- An amount with no price in MXN on a date is in no band there. A line under the list names each such currency, of any month.

The chart (`worth` in `charts.js`):

- One stacked bar for each month, in a window of 12 months, with the debts under zero (the user asked, December 2026, in place of the area). The two buttons slide the window by 6 months, so half of it stays in sight. They show only when the ledger has more than 12 months.
- One month is always picked, with a line and a dot at its net. Pointing at a month picks it, and it stays picked when the pointer leaves. A picked month that slides out gives its place to the nearest one. It goes along to the next level and to Tabla, as the `?period=` of the link, which `charts.js` writes on the click. The month that the page opened with keeps the period as it came (`2026-T2`), and the last month needs none, so that a bookmark does not hold an old one. The links of the menu keep the period of the page, because pointing at a month is not a choice of period.
- The month over the total is a menu of every month (the user asked for a date selector, December 2026). A month out of the window slides it.
- The month and its total stand inside the chart at the top left, in a strip that the bars never reach. The user thought of the bottom right, but the bars are there, and text on them is hard to read.
- The scale of the chart and the scale of the list are the same for every month and every window, so a length always means the same. The list first gave its longest bar the full width in each month, with no scale, and the user could not tell what the bars said.
- In the list, the name stands over the amount, both at the left of the bar, on a phone too. Text on the colors was tried and was hard to read. The bar takes most of its row, and it is the only key to its color: the user found a square of the color beside the name too much. A debt grows to the left of the zero.
- On the first level, a box takes Bienes out of the bars, the list, the total and both scales, because it hardly moves and it is almost half of the chart (the user asked, December 2026). The month then says "sin bienes", so that nobody reads that total as the net worth. The page always opens with everything, so nothing remembers the box. The debts all stay, the loan of a car included. The total counts to its figure then, and in each change of month (the amounts of the list do not: up to 23 at once cannot be read). Everything moves together: each frame draws the page with a part of Bienes, on scales between the two.
- A click on a band, or anywhere on its row, opens it. On a screen with no hover, a finger picks the month and only the rows open a level.
- A date is a month and a year, never a day (the user asked). The last month is the running one. The amounts have no "MXN" beside them: one paragraph under the list says it, and that a month is its last day, and the running one is today. The title is the `.title` row of Reportes, with the levels in place of the pages (the user asked for the same height and size).
- Each band has a part over zero and a part under it, in two stacks, for a debt that is overpaid for a month.
- The colors are d3's `interpolateTurbo` from 5% to 100%, in even steps over the bands of the level, in their order, the same in both schemes. The user chose it in December 2026, on a page with every scheme of d3 and both charts, after the rainbow of the first Dineritos and a fixed color for each account. A new account, or two that change places, moves the colors. Bienes keeps its step when its box is cleared, so nothing changes color then.
- The bars are at 95%, and the lines of both scales stand over them in ink at 14%, because the user wants a hint of the lines on the bars. Behind the bars, they do not show at 95%, and at 75% the colors are washed out.
