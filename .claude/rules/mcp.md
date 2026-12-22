---
paths:
  - "app/mcp.rb"
  - "lib/ledger_tools.rb"
  - "lib/ledger_tools.yml"
  - "test/app/mcp_test.rb"
  - "test/ledger_tools_test.rb"
---

# Claude reads the ledger (`app/mcp.rb`, `lib/ledger_tools.rb`)

`/api/mcp` is a Model Context Protocol server. A person adds it to claude.ai as a custom connector, with a `read` token as its API key, sent as `Authorization: Bearer`. Claude then calls it from Anthropic's servers, on port 443. The user docs are in `docs/setup.md` ("Preguntarle a Claude").

- The transport is Streamable HTTP with no stream and no session. Each POST is one JSON-RPC message, and its answer is plain JSON. A notification gets 202. A GET gets 405, because there is no stream to listen to.
- It has no gem: `initialize`, `ping`, `tools/list` and `tools/call` are one `case`. The answer to `initialize` is the version of the client when it is in `MCP_VERSIONS`, else the first of them.
- A tool that refuses or fails answers `isError: true` with the reason as text, so the model reads it and tries again. A JSON-RPC error is only for a method that the server does not have.
- `Login` finds the token and `api_scope 'read'` checks it (see `signin.md`). `LedgerScope` makes the ledger of the token the current one, so a tool reads only that ledger.

`LedgerTools` has the tools. `lib/ledger_tools.yml` has each definition as `tools/list` gives it, and a name there is a method of the module. The titles and the descriptions are in Spanish, because the person sees them in Claude.

| Tool | From | Answers |
|---|---|---|
| `contexto` | `Config.accounts`, the statement files, one query | Today, each statement account with the closing date of its last statement, and every account with its first and last posting |
| `resultados` | `Reports.income` | Each Income and Expenses account between two dates |
| `balance` | `Reports.balance` | The sheet of one day, with the three made-up equity rows |
| `movimientos` | `Reports.journal_index`, then `Reports.journal` for one page | The postings of an account and its subtree, 500 transactions to a page |
| `consulta` | `Reports.run` with `-f csv` | The rows of a BQL `SELECT` |

- No tool writes. Each definition has `readOnlyHint`.
- An answer is text, CSV where it has rows. Every amount keeps the sign of the ledger, so the figures of two tools add up. The typed tools use the queries of the report pages, so their figures match the pages.
- The ledger knows nothing after the last statement of an account. `contexto` gives that date, and the `instructions` of `initialize` tell the model to say it.
- An answer over 100 KB (`MAX_BYTES`) is cut at a line, and its last line says so. claude.ai takes about 150,000 characters.

The trust boundary: the arguments come from a model, which reads statement text that other people wrote (a payee, a narration).

- `consulta` runs only a query that starts with `SELECT`. rledger 0.25 has no statement that reads or writes a file, and no join (measured: `CREATE TABLE … USING`, `INTO OUTFILE`, `JOIN` and `FROM a, b` do not parse). It does have `CREATE TABLE` in memory, which the `SELECT` rule keeps out.
- The `--` of `Reports.run` keeps a query from being an option (see `reports.md`).
- An account must match `LedgerTools::ACCOUNT`, the same rule as `/journal?account=`. A date becomes a `Date` before it goes into a query. `texto` goes through `Reports.bql_text`.
- `LedgerTools.call` sends only a name of `TOOLS`, so no other method of the module answers.
- Every query runs behind `LedgerFiles` and the ledger's lock, as a report does. There is no timeout: without a join, a query is a few passes over a ledger of 4 MB at most.
