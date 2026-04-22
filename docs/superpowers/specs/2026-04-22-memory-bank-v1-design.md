# Memory Bank — V1 Design

**Status:** Draft, awaiting user review
**Author:** João Malheiros (with Claude)
**Date:** 2026-04-22
**Scope:** Version 1 of the Memory Bank chat app

---

## 1. Purpose

A single-user chat application where the user converses with an LLM (Gemini via RubyLLM) and the LLM decides, in-flight via tool calls, what to save as long-lived memory. Memories are stored as plain Markdown files grouped by a fixed set of four types. Chat history is persisted in SQLite.

The app is designed to host multiple versions side-by-side under distinct route namespaces so storage and extraction strategies can evolve without breaking existing chats. **V1 covers:** role-based memory types, tool-call extraction only, file-based storage, Hotwire web UI.

## 2. Non-goals (V1)

- No authentication / multi-user support.
- No embeddings, semantic retrieval, or RAG. Memories are loaded verbatim into the system prompt.
- No background jobs for memory extraction (everything happens in the request/response cycle via tool calls).
- No JSON API (HTML + Turbo only).
- No import/export of memory files.
- No hardening for public deployment.

## 3. High-level architecture

Three collaborating layers:

1. **Controllers (`V1::ChatsController`, `V1::MessagesController`, `V1::MemoriesController`)** — thin. Handle requests, render Hotwire/Turbo Stream responses, delegate to the agent or memory store.
2. **Agent + tools (`V1::ChatAgent`, `V1::Tools::SaveMemory`, `V1::Tools::DeleteMemory`)** — subclass `RubyLLM::Agent`. Builds the system prompt from current memory state, exposes memory tools to the LLM, runs the Gemini round-trip.
3. **Storage (`V1::MemoryStore`, SQLite via RubyLLM)** — `MemoryStore` owns the four Markdown files. RubyLLM owns `Chat`, `Message`, `ToolCall`, `Model` persistence.

Gemini is the provider, wired via RubyLLM's config block. The API key is pulled from `Rails.application.credentials.dig(:gemini, :api_key)`. Default model: `gemini-2.5-flash`.

## 4. Memory taxonomy

Four fixed types, role-based (the Claude-Code-style taxonomy):

| Type | What it stores | Example |
|---|---|---|
| `user` | Who the user is — role, goals, skills, responsibilities, domain knowledge | "João is a senior Ruby/Rails engineer at Codeminer42" |
| `feedback` | How the user wants to collaborate — corrections, preferences about tone/process, what to avoid or repeat | "Prefers terse answers; skip trailing summaries" |
| `project` | Ongoing work, initiatives, deadlines, people — context that is not derivable from code | "Memory Bank V2 planned after V1 ships; will add embeddings" |
| `reference` | Pointers to external systems, dashboards, docs | "Billing dashboard: grafana.internal/d/billing" |

The type set is closed in V1. Adding a type requires a code change.

## 5. Data model

### 5.1 Tables (created by `bin/rails generate ruby_llm:install`)

- `chats` — one row per conversation. RubyLLM columns: `model_id`, `system_prompt`, timestamps.
- `messages` — `chat_id`, `role` (`user`/`assistant`/`tool`/`system`), `content`, `model_id`, token counts, timestamps.
- `tool_calls` — `message_id`, `name`, `arguments` (JSON), `result`. One row per `save_memory` / `delete_memory` invocation.
- `models` — registry of available LLM models (managed by RubyLLM).

### 5.2 V1 migration (additive)

```ruby
class AddV1ChatFields < ActiveRecord::Migration[8.1]
  def change
    add_column :chats, :version, :string, null: false, default: "v1"
    add_index  :chats, :version
    add_column :chats, :title,   :string
  end
end
```

- `version` — lets future V2 controllers filter cleanly. V1 never reads or writes another version's chats.
- `title` — derived from the first user message (first 60 chars, word-boundary trimmed). Displayed in the sidebar.

### 5.3 Memory files

File tree:

```
storage/memory/
├── user.md
├── feedback.md
├── project.md
└── reference.md
```

Files are created lazily on first write. Each file starts with a fixed header explaining what belongs there; entries are appended below.

Entry format (one per `## <slug>` section):

```markdown
## <slug>

- **Description:** <one-line hook for LLM retrieval>
- **Saved:** 2026-04-22T14:53:00Z
- **Updated:** 2026-04-22T15:10:00Z   <!-- present only after an edit -->

<body, free-form Markdown>
```

- Slug is unique within its type file and serves as the entry's stable ID.
- Append-only on first save; upsert replaces body + description + bumps `Updated`.
- Atomic writes: write to `storage/memory/<type>.md.tmp`, `rename(2)` into place.
- On parse: split on `\n## `. Duplicate slugs → keep the first, log a warning. Malformed blocks → skip with a warning.

## 6. Components

### 6.1 `V1::ChatAgent` (`app/agents/v1/chat_agent.rb`)

Subclasses `RubyLLM::Agent`. Sketch:

```ruby
class V1::ChatAgent < RubyLLM::Agent
  chat_model Chat
  model "gemini-2.5-flash"

  instructions current_date: -> { Date.current.iso8601 },
               memories:     -> { V1::MemoryStore.new.render_for_prompt }
  # The template body (a Markdown string with %{current_date} and %{memories}
  # interpolations) is defined alongside the agent. The exact location
  # (inline string, separate ERB template, or `.prompt.md` file) is an
  # implementation detail to settle when wiring the agent — the RubyLLM DSL
  # supports all three. The conceptual contract is fixed: two lazy inputs
  # (`current_date`, `memories`) are interpolated into a fixed template.

  tools do
    [V1::Tools::SaveMemory.new, V1::Tools::DeleteMemory.new]
  end
end
```

Controller usage:

- `V1::ChatsController#create` → `chat = V1::ChatAgent.create!` → redirect to `/v1/chats/:id`.
- `V1::MessagesController#create` → `agent = V1::ChatAgent.find(params[:chat_id])` → `agent.ask(content)` (streaming variant for Turbo).
- Call `sync_instructions!` on resume so code changes to the prompt propagate to existing chats.

### 6.2 Tools

Inherit from `RubyLLM::Tool`. Each declares name, description, param schema, and an `execute` method delegating to `V1::MemoryStore`.

- `V1::Tools::SaveMemory` — params: `type` (enum: user/feedback/project/reference), `slug` (string, ≤ 64 chars, kebab or snake case), `description` (string, ≤ 140 chars), `body` (string). Upsert semantics. Returns `{ok: true, type:, slug:, created: bool}` on success or `{ok: false, error:}` on failure.
- `V1::Tools::DeleteMemory` — params: `type`, `slug`. Returns `{ok: true, type:, slug:}` if the entry existed and was removed, `{ok: false, error: "not_found"}` otherwise.

Invalid args (unknown type, missing field, slug too long) → `{ok: false, error: "..."}`. The LLM sees the error and decides how to recover.

### 6.3 `V1::MemoryStore` (`app/services/v1/memory_store.rb`)

Plain Ruby service, no LLM awareness. Memory root configurable via `Rails.configuration.x.memory_bank.v1_root` (defaults to `Rails.root.join("storage/memory")`).

Public API:

- `list(type)` → `Array<Entry>`
- `find(type, slug)` → `Entry | nil`
- `upsert(type, slug, description:, body:)` → `Entry` (sets `created_at` on insert, `updated_at` on update)
- `delete(type, slug)` → `true | false`
- `render_for_prompt` → `String` — formatted block embedded into the agent's system prompt (sections per type, each entry rendered as slug + description + body).
- `load_all` → `Hash<Symbol, Array<Entry>>` — used by the memories UI.

Internals:
- One file-backed repository per type, lazily initialized.
- Parser: `File#read` + `split("\n## ")` with frontmatter-like key/value parsing for the three metadata lines. No YAML parser dependency.
- Writer: render → `File.atomic_write` (Rails built-in helper).
- Single-user, single-process — no file locking needed; if we add background jobs later, revisit.

### 6.4 Controllers

- `V1::ChatsController` — `index` (list chats, filter `version: "v1"`), `show` (render chat page), `create` (new `V1::ChatAgent.create!`), `destroy`.
- `V1::MessagesController` — `create` only. Accepts `content`; calls the agent; streams response via Turbo.
- `V1::MemoriesController` — `index` (renders all memories grouped by type), `create` (manual new entry — `type` in body), `update` and `destroy` (identified by `:type` + `:slug` from the URL).

### 6.5 Routes (`config/routes.rb`)

```ruby
root to: redirect("/v1/chats")

namespace :v1 do
  resources :chats, only: %i[index show create destroy] do
    resources :messages, only: %i[create]
  end

  get    "memories",              to: "memories#index",   as: :memories
  post   "memories",              to: "memories#create"
  patch  "memories/:type/:slug",  to: "memories#update",  as: :memory,
         constraints: { type: /user|feedback|project|reference/ }
  delete "memories/:type/:slug",  to: "memories#destroy",
         constraints: { type: /user|feedback|project|reference/ }
end
```

Flat route shape (not nested `resources`) because the composite key `(type, slug)` is awkward to express with `param:` and the type set is closed. The regex constraint rejects unknown types at the router, so the controller only ever sees valid types.

### 6.6 Views

- `app/views/v1/chats/index.html.erb` — sidebar + empty state.
- `app/views/v1/chats/show.html.erb` — three-column layout (chat list / thread / memories panel).
- `app/views/v1/chats/_message.html.erb`, `_tool_call_chip.html.erb`, `_composer.html.erb`.
- `app/views/v1/memories/_panel.html.erb`, `_entry.html.erb`, `_drawer.html.erb`.
- `app/views/layouts/v1.html.erb` — V1-specific layout.

### 6.7 Stimulus

- `chat_form_controller.js` — submit-on-enter, shift-enter newline, auto-resize textarea.
- `memory_drawer_controller.js` — open/close the edit drawer.

### 6.8 Styling

Propshaft + a single stylesheet (`app/assets/stylesheets/v1.css`). No Tailwind/Bootstrap in V1.

## 7. Chat flow

1. User submits the composer form. Browser sends `POST /v1/chats/:id/messages`.
2. `V1::MessagesController#create` loads the `Chat`, instantiates `V1::ChatAgent.find(chat.id)`, returns an initial Turbo Stream that appends the user bubble and an assistant-bubble placeholder.
3. Controller kicks off `agent.ask(content)`. RubyLLM:
   - Builds the system prompt (interpolating current memories from `MemoryStore#render_for_prompt`).
   - Sends the message + tool definitions to Gemini.
   - Handles any `save_memory` / `delete_memory` tool calls in-loop, invoking the tool classes, feeding results back to Gemini until it returns a final assistant message.
   - Persists the assistant `Message` and any `ToolCall` rows via `acts_as_chat`.
4. As the assistant response streams, the controller broadcasts token chunks via `Turbo::StreamsChannel` to the chat's channel. The placeholder fills in live.
5. If any tool call touched memory, broadcast a `replace` of the memories panel frame so the right-hand column reflects the new state.
6. Tool-call chips render inline within the assistant message thread ("Saved to `user.md` → `role`").

**Streaming risk:** Gemini tool calls interleaved with streaming can be finicky. If streaming proves unstable in practice, V1 falls back to a non-streaming `ask` that renders the whole assistant message after completion. Documented as a known risk; revisit during implementation.

## 8. Error handling

### 8.1 LLM / API failures

- Catch `RubyLLM::Error` at the controller boundary.
- Replace the placeholder assistant bubble via Turbo Stream with an error state: message + retry button. Retry re-submits the last user message.
- No automatic retries in V1.
- RubyLLM's persistence flow cleans up the empty assistant message on failure (per docs) — no orphan rows.

### 8.2 Tool execution failures

- Tool catches exceptions and returns `{ok: false, error: "<msg>"}` to the LLM.
- Invalid args (unknown type, missing field, slug too long) also return a structured error — never raise into the LLM loop.
- The LLM can retry with corrected args or surface the error to the user.

### 8.3 Memory file issues

- Parser logs warnings and skips malformed or duplicate entries; never raises on a partially bad file.
- Writes are atomic (`File.atomic_write` or tmp+rename).

### 8.4 Missing Gemini key

- `config/initializers/ruby_llm.rb` checks `Rails.application.credentials.dig(:gemini, :api_key)` at boot. Missing → log warning, do not halt boot (so tests run without the key).
- Controller catches the resulting auth error from Gemini and renders a clear "Gemini API key not configured" page.

## 9. Testing

Test framework: Minitest (Rails default).

### 9.1 Unit

- `test/services/v1/memory_store_test.rb` — upsert/list/find/delete/render_for_prompt round-trips; missing file; empty file; malformed entry; duplicate slug warning; atomic write. Uses `Dir.mktmpdir` for isolation.
- `test/tools/v1/save_memory_test.rb`, `delete_memory_test.rb` — invalid args, success, store failures.
- `test/agents/v1/chat_agent_test.rb` — model id, instructions interpolation, tools list.

### 9.2 Integration (controllers)

- `test/controllers/v1/chats_controller_test.rb` — index/show/create/destroy; version filter.
- `test/controllers/v1/messages_controller_test.rb` — stubbed agent; assert Turbo Stream structure.
- `test/controllers/v1/memories_controller_test.rb` — CRUD round-tripped via `MemoryStore`.

### 9.3 System (one golden path)

- `test/system/v1/chat_flow_test.rb` — Capybara. Open chat → send a message whose stubbed LLM response includes a `save_memory` tool call → assert user and assistant bubbles appear AND the memories panel shows the new entry.

### 9.4 LLM stubbing

- `test/support/ruby_llm_stub.rb` intercepts `RubyLLM::Agent#ask` with a scripted sequence (reply text + synthetic tool calls). All tests use it. Gemini is never hit in CI.

Verification command: `bin/rails test && bin/rails test:system`.

## 10. Configuration

- `config/credentials.yml.enc` — `gemini.api_key`.
- `config/initializers/ruby_llm.rb` — configures RubyLLM with the key and default provider.
- `config/application.rb` — sets `config.x.memory_bank.v1_root = Rails.root.join("storage/memory")` (overridable in tests).
- `.gitignore` — `storage/memory/*.md` added (per-machine content, not committed).

## 11. Open items / deferred to V2

- Embeddings + semantic retrieval.
- Summarization/compaction of large memory files.
- Multi-user support with user-scoped memory roots.
- Import/export (e.g., load a pre-seeded set of memory files).
- JSON API surface.
- Authentication for public deployment.

## 12. Glossary

- **Agent** — instance of `RubyLLM::Agent`. Bundles model, instructions, tools, and the tool-call loop.
- **Memory** — a single named entry inside a type file.
- **Type** — one of `user`, `feedback`, `project`, `reference`.
- **Slug** — stable identifier of a memory within its type file.
- **Tool** — a callable the LLM can invoke (`save_memory`, `delete_memory`).
