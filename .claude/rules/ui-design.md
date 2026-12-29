---
paths:
  - "app/views/**/*"
  - "public/style.css"
  - "public/poll.js"
  - "public/menu.js"
  - "app/menu.rb"
---

# Design rules (`public/style.css`)

- White ground (near black in dark mode), black ink, warm greys, thin rules. One set of tokens with `light-dark()`. Each text pair is at least 4.5:1 in both schemes, and the comments in `:root` give the ratios.
- The menu is black in both schemes (`color-scheme: dark` on `.side`).
- Yellow (`--key`) is for the wordmark and the primary button. A page has one yellow button, its main action. Yellow never sits on white as text or as a thin mark. A count on a yellow button is in an ink disc (`.tally`).
- "Subir PDF" is never yellow, and "Guardar todo" is a plain button.
- A link has the color of the text, with a thin line under it in a table, a list or the first row.
- Alert red (`--alert`) is only for things that need action.
- Color stands for a thing in the two Resumen charts only (Patrimonio and the Sankey). The blue of the income (`--income`) is not in the palette, so a change of palette leaves it alone.
- Color is never the only signal. A status is a glyph and a word (`.status.<name>`): ● done, ○ pending or queued, ◐ running, ▲ missing or to do, ■ failed.
- An empty page says what to do next.
- A button that takes something away and cannot be undone asks once more: a `<details class="ask">`, or a page of its own for a ledger or a person.
- IBM Plex Sans for text, at 400 to 700. IBM Plex Mono for Beancount, dates and amounts.
- A mark is a text glyph. The exceptions are three inline SVG icons: the two of the menu's button, and `App::PENDING_ICON`. A button of one icon has its name in `aria-label` and in `title`.
- A segmented control (`.toggle`) shows the views of one thing.

## The first row of a page (`title`, in `app/menu.rb`)

The name of the page, its views as tabs, and one thing at the right: a plain button or the date of the data. A page under another one (an account, an upload, a corrida, a file, a document) starts with the way back, "‹ Cuentas". The Dashboard has no first row.

## The menu (`app/menu.rb`, `_menu.erb`, `public/menu.js`)

- 84rem and up: always open. 60rem to 84rem: shrinks to a bar of 4rem, and `localStorage` remembers it. Under 60rem: no bar, but a floating button that opens a drawer.
- `menu.js` runs in the `<head>` with no `defer`, so a page never paints the wrong state first.
- A page deeper than the menu marks the entry with the longest prefix in `App::MENU`.
- The settings have their own menu (`SettingsMenu`, in `ledgers-admin.md`), with no counts.
- Hide a count with `visibility: hidden`, because a transparent one still takes clicks. Its style follows the class of `<html>`, not `aria-expanded`, which is set after the first paint.
- The red counts are `Dashboard#to_do` and the errors. When an account or a statement is broken, the menu shows no counts (`waiting_counts`), because it is also on the page that repairs it.

## Running statuses (`orbit`, `public/poll.js`)

A page with a running status follows itself every 3 s: `head(refresh: 3)` writes `<meta name="poll">`. Each new running status needs `orbit(status)` first inside its element. With reduced motion, the ◐ stays.

- `poll.js` fetches `location.href` and swaps each child of `<main>`, and the counts of the menu, whose HTML changed. So only a GET route can be polled, and a 422 page that answers a POST shows a still ◐.
- It stops when the fresh page has no marker, and after the person types or submits. It waits while a dialog is open or the tab is hidden.
- Revisar does not follow the job of its guesses: the corrida page leads back to it.

## Tables

- Under 40rem, each table becomes a list of blocks: the first cell is the heading, and each `td[data-label]` a label and a value. An empty cell disappears, so write a cell that can be empty with no whitespace inside it.
- The tables of Facturas have the class `parties`: a first cell that wraps, and on a phone the plain list of blocks, not the two columns of `.report`.
- A phone shows no column headings.

## The printed document (`main.document.printed`)

A white sheet of letter width, light in both schemes, with a root font size of 12px, so a rem there is smaller. `@page` is in the view, so that no other page gets it. The bar over the sheet does not print.
