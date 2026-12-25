---
paths:
  - "app/mcp.rb"
  - "lib/ledger_tools.rb"
  - "lib/ledger_tools.yml"
  - "test/app/mcp_test.rb"
  - "test/ledger_tools_test.rb"
---

# Claude reads the ledger (`app/mcp.rb`, `lib/ledger_tools.rb`)

`/api/mcp` is a Model Context Protocol server. A person adds it to claude.ai as a custom connector, with a `read` token. The user docs are in `docs/setup.md` ("Preguntarle a Claude").

- The transport is Streamable HTTP with no stream and no session: each POST is one JSON-RPC message with a plain JSON answer. A notification gets 202, and a GET gets 405. There is no gem.
- A tool that refuses or fails answers `isError: true` with the reason as text, so the model reads it and tries again. A JSON-RPC error is only for an unknown method.
- `LedgerTools` has the tools, and `lib/ledger_tools.yml` their definitions. A name there is a method of the module. The titles and the descriptions are in Spanish, because the person sees them in Claude.
- No tool writes. Each definition has `readOnlyHint`.
- The typed tools use the queries of the report pages, so their figures match. Every amount keeps the sign of the ledger.
- The ledger knows nothing after the last statement of an account. `contexto` gives that date, and the `instructions` of `initialize` tell the model to say it.
- An answer over 100 KB (`MAX_BYTES`) is cut at a line, and its last line says so. claude.ai takes about 150,000 characters.

The trust boundary: the arguments come from a model, which reads statement text that other people wrote (a payee, a narration).

- `consulta` runs only a query that starts with `SELECT`. rledger 0.25 has no statement that reads or writes a file, and no join. Test that again before a new version.
- The `--` of `Reports.run` keeps a query from being an option (see `reports.md`).
- An account must match `LedgerTools::ACCOUNT`, the same rule as `/journal?account=`. A date becomes a `Date` before it goes into a query. `texto` goes through `Reports.bql_text`.
- `LedgerTools.call` sends only a name of `TOOLS`, so no other method of the module answers.
- Every query runs behind `LedgerFiles` and the ledger's lock, as a report does.
