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

What the person has and owes, month by month: a stacked area, and under it one row for each band. It is a section of its own at the top, and not a report, because it answers "how am I doing" and not "what happened in this period". It may become the home page.

- The dates are the last day of each closed month after the month of the first transaction, and today. The first month is left out because only some accounts are in the ledger then, and the rest look like growth (the user asked, December 2026). It goes back ten years at most, because each date is a query and a typo in a year would ask for thousands. Each date is one `Reports.worth`. The total of a date is the "Patrimonio neto" of Balance general on that day (checked for each month of the user's ledger in December 2026).
- Everything comes from the ledger. The user does not want balances typed by hand, nor the history of Dineritos in here.
- `App.net_worth` keeps the months in memory, one answer per ledger, because a query takes 85 ms on the droplet. The key is the list of files from `LedgerFiles.all` with their times, not the stamp of `ledger_errors`, which sees only `.beancount` files. So each request also checks that the ledger is safe before it shows a kept answer.

The levels:

- `/patrimonio` shows the groups. `/patrimonio/<group>` shows the accounts right under the root of the group, and `?account=` goes further down. Each level is a page, so the back button closes it. A band with one account opens its journal.
- `account` only filters names that the ledger already has, and one that is not in the group is 404. It never reaches a query.
- `NetWorth#group`: Deudas is `Liabilities`. Inversiones is `Assets:Investments`. Otros is `Assets:Accounts-Receivable` and `Assets:Transfers`. Efectivo is what has a statement in `accounts.yaml`, closed accounts included. Bienes is the rest: property and cars.
- An amount with no price in MXN on a date is in no band there. A line under the list names each such currency, of any month.

The chart (`worth` in `charts.js`):

- The title row gives the month and the total, and the cursor and its dot show that point on the chart. It is the last month until the person points at another, which writes its figures there and in the list, whose rows are in the order of the bands. A click on a band opens it. On a screen with no hover, a finger picks the month and only the rows open a level.
- A date is a month and a year, never a day (the user asked). So a point stands on the mark of its month, not at its last day, which is next to the mark of the month after. The last month is the running one.
- A row is a bar with its name and its amount on it, at the left edge of every bar, so they do not move while the bars grow (the user asked; in Dineritos they followed the end of the bar). The name is a link in black and not in cobalt, which cannot be read on most of the bars.
- Each band has a part over zero and a part under it, in two stacks. With d3's diverging offset, a month at zero drew a line across the other bands.
- The colors are the ones of the chart of Dineritos, as the user asked: 11 even steps of d3's `interpolateRainbow` at 80% over its grey page (`#e9edef`), checked against a screenshot. The first try took other steps of the rainbow, at 80% over white, and the user did not recognize them. On the dark ground they are at 45%, not the 60% of Dineritos, because the text is on them. Dineritos spread the rainbow over the number of accounts, so a new account moved every color. Here a slot is fixed, given in the order in which the accounts appear in the ledger. There are 24, because the user has held 23 securities at one broker, and the next ones are grey.
