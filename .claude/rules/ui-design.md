---
paths:
  - "app/views/**/*"
  - "public/style.css"
  - "public/poll.js"
  - "public/menu.js"
  - "app/menu.rb"
---

# Design rules (`public/style.css`)

The palette is black and yellow (the user chose it in December 2026, over the cobalt of before and over a dark blue):

- White ground (near black in dark mode), black ink, warm greys, thin rules.
- The menu is black in both schemes (`color-scheme: dark` on `.side`, so its tokens are the dark ones), with the wordmark in yellow and a yellow mark beside the current page. On the login page, the wordmark is a black block as wide as the form under it (`cqi` units), with no tagline.
- A link has the color of the text. In a table, a list or the first row of a page, and on a button that is only a word, a thin line under it (`--rule`) says that it can be clicked. A chart part under the pointer turns yellow, and the caret's line has a yellow tint.
- Yellow (`--key`) for the wordmark and the primary button, with ink on the button. A page has one yellow button, its main action. So Editar hides Revisar, because the editor has its own Guardar. Yellow never sits on white as text or as a thin mark: it is 1.5:1. A count on a yellow button is in an ink disc (`.tally`), because red on yellow is 3:1.
- An account page is one level under Cuentas. Its first row is "‹ Cuentas" with the account's tabs at the right (Estados, Configuración, Reglas). A new account, an upload, a corrida and a file start the same way. Under it, the title row sits between two rules, 1rem above and below. On a statement, the title is the account and the month: the month is the period menu, with a chevron drawn by two borders and the ‹ › arrows after it.
- "Varios cambios" is a band in the gutter's tint (`.held`) at the top of the page, on every page while the mode is on. "Guardar todo" there is a plain button, not yellow: the page under it keeps its own main action.
- The icon of the app is a yellow D on black, heavier than the D of the wordmark so that it reads when it is small: `icon.svg`, `favicon.ico` and `apple-touch-icon.png` in `public/`, linked in `_head.erb`.
- The pages draw three icons, inline SVG: the three lines and the arrow of the menu's button, and `list-plus` of Lucide (ISC license), in `App::PENDING_ICON`. The last one is the switch of "Varios cambios", a square button (`button.square`) with no words, and it is before the name in the band, so the band says what the icon means. A button of one icon has its name in `aria-label` and in `title`. Each other mark is a text glyph.
- A segmented control (`.toggle`) shows the views of one thing. The current view has the gutter's tint (`--gutter-alt`), not a solid block, so the yellow button stays the loudest thing on the page.
- Color stands for a thing in the two Resumen charts only: the bands of Patrimonio (the Turbo scale of d3, see `patrimonio.md`), and the sides of the Sankey: income blue (`--income`), expenses orange, a gain green and a loss red. The blue has its own token because it was `--accent`, and the black and yellow palette turned it black. The user asked for it back, December 2026. The list under Patrimonio and the labels of the Sankey name each one, so a color is still never the only signal.
- The alert red (`--alert`) only on things that need action: the marks (■, ▲, a band, the error disc) and the words of a missing or failed status. The counts of the menu are discs in the light red of the dark scheme, 7.5:1 on black.
- IBM Plex Sans for text, at 400, 500, 600 and 700. IBM Plex Mono for Beancount, dates and amounts.
- One set of tokens with `light-dark()` for both color schemes. Each text pair is at least 4.5:1 in both, and the comments in `:root` give the ratios. The tints are set by eye for each scheme, because a percentage mix disappears on a dark ground.

## The first row of a page (`title`, in `app/menu.rb`)

The name of the page, its views as tabs, and one thing at the right: a plain button or the date of the data. The menu has the names of the other pages, so the row never repeats them. A page with a yellow button has it lower, with its form. The Dashboard has no first row: it starts with what waits (the approved mock).

## The menu (`app/menu.rb`, `_menu.erb`, `public/menu.js`)

The user designed it in December 2026, in rounds. The groups Finanzas and Documentos are words, not links. A page deeper than the menu marks the entry that it hangs from (`App::MENU`, the longest prefix wins).

- **84rem and up**: always open, with no button. There the page has its whole width beside the open menu, so shrinking it would give nothing.
- **60rem to 84rem**: the whole line of the wordmark is the button, with an arrow at its end. The menu shrinks to a bar of 4rem with the D and the arrow, which turns around, and the page beside it moves too. The entries start right under the wordmark at every width, so nothing jumps. The browser remembers the choice (`localStorage`), and `menu.js` runs in the `<head>` with no `defer`, so a page never paints the other state first.
- **Under 60rem**: no bar at all (the user asked). A floating button at the bottom right opens a drawer from the left. The shade, Escape and the button close it. Each `main` has 6rem at its end, so its last line scrolls clear of the button.
- The wordmark is not a link: it was one, under the arrow, and two controls in one line looked wrong. Dashboard goes to the same page.
- A count that is only transparent still takes clicks, so the one that does not show is `visibility: hidden`, not only transparent. It follows the class of `<html>`, not `aria-expanded`, which is set after the first paint and made it flash.
- The red counts are things to do: `Dashboard#to_do` (a statement missing, failed or to review, and the uploads that wait) and the errors. Subidas has the uploads again, so the button leaves that count out of its sum. A failed balance is in Errores, and the transfers are only on the page, because they need a query. They read every statement of two periods on each page, 4.6 ms on the real ledger. When an account or a statement is broken, the menu shows no counts, because it is also on the page that repairs it (`waiting_counts`).
- The width of `main` changes with the menu, and the charts follow it (see Charts).

## Statuses, polling and tables

A status is a glyph and a word (`.status.<name>`): ● received or ok, ○ pending or queued, ◐ running, ▲ missing or to do (por confirmar, por revisar), ■ failed. Color is never the only signal. An empty page says what to do next.

While something runs, the `orbit` helper puts a 3×3 grid in place of ◐: a comet laps its edge, and the word shimmers. It copies the Orbit loader of beautifului.dev (asked in November 2026). It is CSS only, and with reduced motion the ◐ stays. Each new running status needs `orbit(status)` first inside its element. Motion that outlives its job would lie, so a page with a running status follows it every 3 s (the Dashboard, Cuentas, the job page, Subidas). `head(refresh: 3)` writes `<meta name="poll">` and loads `public/poll.js`:

- The page fetches itself and swaps each child of `<main>` (and the counts of the menu) whose HTML changed. So nothing flashes, the scroll stays, a comet keeps its lap until its own part changes, and the job log grows in place.
- It stops when the fresh page has no marker, and after the person types or submits, so it never wipes an edit. A hidden tab sends no request.
- While a dialog is open (a sheet of the Bandeja), it sends no request and swaps nothing. It goes on when the dialog closes. Typing in a dialog does not stop it, because the close resets the fields of the dialog.
- A redirect (the session ended) or an error status reloads the page. A failed request tries again on the next tick, so a deploy does not end it.
- The polled pages are GET routes only, because the script fetches `location.href`. A refused action (a 422 page that answers a POST, as in the Bandeja) does not poll, so it shows a running status as a still ◐, with no orbit.
- Revisar does not follow "Sugiriendo cuentas": the corrida page leads to Revisar when the guesses are in, and the page then opens whole.

Under 40rem, each table becomes a list of blocks. The first cell becomes the heading, and each `td[data-label]` becomes a label and a value. An empty cell disappears. So write a cell that can be empty with no whitespace inside it.

"Por ligar" is a `parties` table with the class `pairs`: the box of a pair is before the name of its document, in one flex row, and the transaction has its account under it. A table of Facturas has the class `parties`: the numbers of a report (`.amount`, `tr.total`) and a first cell that wraps, because a legal name can be long. On a phone it stays the plain list of blocks, not the two columns of `.report`, because it has up to seven numbers a row. A total that is the last row has no rule under it: it closes the table. The page of one document (`main.document`) starts as an account page does: the way back ("‹ CFDIs de 2025") at the left of one row, and at the right the arrows to the documents around it (a `.period`, with a grey glyph where there is none) and the XML. The list of one party is one level under the tax year, as an account page is under Cuentas: "‹ Año fiscal 2025", then the name of the party in an `.account-head`, with the year menu at its right (`.controls`). Its title is the other party, with two notes under it: what the document is, and its states (`.states`, the one note where a link has the color of a link). The total is at the right, with its pesos under it when the currency is another. Under the headline, `details.linker` is a box with a rule around it: one row for each transaction (its date, its words over its account, its amount), a candidate as a label with its checkbox and a linked one as a link with "Quitar", then the yellow "Ligar" and the search. What the person does not ask for is in a `details.fiscal` at the end, "Datos fiscales", closed. The printed representation is `main.document.printed`: a white sheet of letter width on a grey ground, with a bar over it (the way back and the one button, which does not print). It is light in both schemes, because paper is white, and its root font size is 12px, so every rem of the page is smaller than in the app. On paper the sheet loses its border and its padding, and `@page` (in the view, so that no other page gets it) sets letter and 1.5 cm. The foot and the sums do not break across pages, and a heading stays with what follows it. Its facts are `dl.facts`: label and value side by side for a party, `.wide` for a grid of label over value, and `.sums` for the totals at the right under the tables, with the last one in bold. On paper (`@media print`) the menu and that first row do not show. Over the tables, `.figures` is a `dl` of the year's sums, each a small muted label over a number in mono, with the result (Neto) in bold. The name of a section there is the first line of its table: the `h2` has no rule and no room under it, so the column headings sit right below it. A phone shows no column headings, so there the name keeps its rule.
