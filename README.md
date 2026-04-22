# Memory Bank

A personal chat app backed by a persistent, typed memory system. You chat with
Gemini (via RubyLLM); the LLM decides what to remember via `save_memory` /
`delete_memory` tool calls; memories live as plain Markdown files on disk.

## V1 at a glance

- Single-user, no authentication.
- Four memory types (`user`, `feedback`, `project`, `reference`) — one file each.
- Tool-call extraction only; no background jobs.
- HTML + Hotwire UI at `/v1/...`. No JSON API.
- SQLite-backed chat history via RubyLLM's `acts_as_chat`.

## Setup

```bash
bundle install
bin/rails db:migrate
bin/rails credentials:edit   # add `gemini: { api_key: "..." }`
bin/rails server
```

Open http://localhost:3000 — it redirects to `/v1/chats`.

## Tests

```bash
bin/rails test
bin/rails test:system
```

## Layout

- `app/agents/v1/chat_agent.rb` — the agent.
- `app/tools/v1/tools/*.rb` — LLM-callable tools.
- `app/services/v1/memory_store.rb` — file CRUD.
- `storage/memory/*.md` — memories (gitignored).
- `docs/superpowers/specs/2026-04-22-memory-bank-v1-design.md` — design spec.
