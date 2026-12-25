---
paths:
  - "lib/llm.rb"
  - "lib/openai_client.rb"
  - "lib/anthropic_client.rb"
  - "lib/usage.rb"
  - "lib/prompt_spec.rb"
  - "prompts/*/spec.json"
  - "test/llm_test.rb"
  - "test/openai_client_test.rb"
  - "test/anthropic_client_test.rb"
  - "test/usage_test.rb"
---

# The model: `LLM`, the clients and the usage

- `LLM` (`lib/llm.rb`) is the seam between providers: the typed errors, one shared `Transport` over `Net::HTTP`, `LLM.client`, `LLM.key_var` and `LLM.report`. A new provider is one class and one entry in `LLM::PROVIDERS`.
- A client has two methods: `extract(pdf_path, spec) -> Hash` for a PDF, and `ask(text, spec) -> Hash` for text. The keys of the spec go to the API as they are, except those that start with `_`.
- Each client writes one `Usage` row per call, before it parses the answer, because the call is paid either way. The row names the owner of the ledger, who pays, and the upload (`incoming/<token>/`), so a second extraction of one upload counts as a retry.
- `Usage::PRICES` is USD per million tokens, which is also micro-dollars per token. A test makes sure that each model in `prompts/` has a price. An unknown model, such as each Anthropic one, costs 0 with a warning in the job log.
- `usage` has no foreign keys, so the cap still counts the calls of a deleted ledger. `Usage.cap_micros` is 3 USD when the user's cap is NULL. The month is in local time.
- `OpenAIClient` uses the Responses API in background mode. OpenAI sometimes leaves a response `queued` for good, so one still queued after 60 s is cancelled and sent once more. A second one stuck is an `APIError`. A response past `LLM_TIMEOUT` is cancelled too, so it never bills later.
- `AnthropicClient` sends one Messages request with the PDF as a `document` block. A `stop_reason` other than `end_turn` is an `APIError`.
- `PromptSpec` joins `spec.json`, `instructions.txt` and `schema.json` from `prompts/<type>/`, and adds `_prompt`, the type. `plata` is the Alpaca prompt with the advisor of the user's own account, and `alpaca` the general one.
