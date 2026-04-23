# Memory Bank — V3 Design

**Status:** Draft, awaiting user review
**Author:** João Malheiros (with Claude)
**Date:** 2026-04-22
**Scope:** Version 3 of the Memory Bank chat app. Additive; ships parallel to V1 and V2.

---

## 1. Purpose

V3 moves memory storage from Markdown files to a SQLite-backed `memories` table, and adds **provenance**: every memory row tracks the chat and message that created it, and the chat and message that last updated it. The motivation is two-fold:

1. **Atomicity + query hygiene.** V2's consolidation job writes to the same files that the foreground chat agent reads. A DB gives us transactions, unique indexes, and a single source of truth without file-locking gymnastics.
2. **Relationships.** The UI can show "this memory came from chat X"; the consolidation agent can query "memories touched in this window" directly (`WHERE last_updated_by_message_id IN (...)`) instead of joining `tool_calls`.

V3 is **additive**. V1 and V2 stay exactly as they are today, writing to `storage/memory/*.md`. V3 ships with `/v3/...` routes and new chats opt in by visiting them. The `chats.version` column (already present since V1) tags V3 chats as `"v3"`.

## 2. Non-goals (V3)

- No embeddings, semantic retrieval, or vectorized DB. (Deferred to V4.)
- No per-chat memory scoping — memories stay global, visible to every V3 chat's agent.
- No migration of V1/V2 file-backed memories into V3. V3 starts with an empty table; users reseed via the UI if they want.
- No changes to V1 or V2. Their routes, controllers, agents, tools, and storage layer remain untouched and frozen.
- No auth, multi-user support, or JSON API.
- No full event log for memory writes (we picked row-level pointers; see §5.1).
- No soft-delete — `delete_memory` hard-deletes the row.

## 3. Relationship to V1 and V2

V3 is purely additive. V1 and V2 continue to work exactly as today:

- `/v1/...` and `/v2/...` routes, controllers, agents, tools, views — **unchanged**.
- `V1::MemoryStore` — **unchanged**. V1 and V2 keep reading and writing the same `storage/memory/*.md` files.
- `chats.version` column — existing V1/V2 chats keep their values; new chats created via `/v3/...` get `version = "v3"`.

Existing V1/V2 chats cannot be "upgraded" to V3 — their memory history lives in the files and is invisible to V3 agents. Users who want V3 behavior start a new chat under `/v3/chats`.

The `ConsolidationEvent` model from V2 is **reused** by V3 (same table, same AR model); only the view partial is duplicated under `v3/`. V3 consolidation runs write their rows into the same `consolidation_events` table.

## 4. High-level architecture

Components (all under a new `V3::` namespace):

| Component | Role |
|---|---|
| `Memory` (ActiveRecord) | Single AR model for the `memories` table. Four closed types (`user`, `feedback`, `project`, `reference`) via a `type_tag` string column + inclusion validation. |
| `V3::MemoryStore` | DB-backed replacement for `V1::MemoryStore`. Same conceptual API (`list`, `find`, `upsert`, `delete`, `render_for_prompt`, `load_all`) so the prompt template stays interchangeable. Takes a `provenance:` hash on `upsert`. |
| `V3::Tools::SaveMemory` / `V3::Tools::DeleteMemory` | `RubyLLM::Tool` subclasses. Same contract and structural-compression rules as V2. Each instance is constructed with a `provenance:` lambda resolved at execute time. |
| `V3::ChatAgent` | `RubyLLM::Agent` subclass. Same shape as `V2::ChatAgent` but wires its tools with a provenance lambda that points at the current chat and its latest user message. |
| `V3::ConsolidationAgent` | `RubyLLM::Agent` subclass. Same shape as `V2::ConsolidationAgent`; its "inline saves during this window" prompt section is built from a native DB query instead of a `tool_calls` join. |
| `V3::ConsolidateMemoriesJob` | ActiveJob on Solid Queue. Same signature and flow as V2's job; provenance lambda is bound to the boundary user message. |
| `V3::ChatsController`, `V3::MessagesController`, `V3::MemoriesController` | Near-copies of V2's, namespaced and filtered to `version: "v3"`. |

Reused from V1/V2:
- `Chat` / `Message` / `ToolCall` / `Model` AR models from RubyLLM.
- `ConsolidationEvent` model + table (V3 writes new rows; chip partial is duplicated under `v3/`).
- `RubyLLMStub` test harness (extended to script V3 agents).

New persistence: one table, `memories` (§5.1).

## 5. Data model

### 5.1 New table: `memories`

```ruby
class CreateMemories < ActiveRecord::Migration[8.1]
  def change
    create_table :memories do |t|
      t.string  :type_tag,    null: false  # user | feedback | project | reference
      t.string  :slug,        null: false, limit: 64
      t.string  :description, null: false, limit: 140
      t.text    :body,        null: false

      t.references :created_by_chat,         foreign_key: { to_table: :chats },    null: true
      t.references :created_by_message,      foreign_key: { to_table: :messages }, null: true
      t.references :last_updated_by_chat,    foreign_key: { to_table: :chats },    null: true
      t.references :last_updated_by_message, foreign_key: { to_table: :messages }, null: true

      t.timestamps
    end

    add_index :memories, [:type_tag, :slug], unique: true
    add_index :memories, :type_tag
  end
end
```

Column notes:

- **`type_tag`** rather than `type` to avoid Rails STI's reserved column. Enforced at the model layer via `validates :type_tag, inclusion: {in: %w[user feedback project reference]}`. No DB `CHECK` constraint is added — Rails 8 SQLite migrations don't add one by default and the enum is enforced at AR level.
- **Provenance FKs** (`created_by_chat_id`, `created_by_message_id`, `last_updated_by_chat_id`, `last_updated_by_message_id`) are **nullable**. Manual creates/edits via the UI leave them null.
- **On chat or message deletion**, provenance FKs are **nullified**, not cascaded. A memory outlives the chat that created it. Implemented via `dependent: :nullify` on the reverse `has_many` associations (§5.3).
- **No soft-delete column.** `delete_memory` hard-deletes the row. The `ConsolidationEvent` chip already records that a delete happened during a consolidation run, and inline deletes via the chat agent are traceable via `tool_calls` if ever needed.
- **No `created_by_consolidation_event_id`.** When the consolidation agent saves a memory, the stamped message id is the **boundary user message** that triggered the run. Inline vs consolidation provenance can be inferred after the fact (message id matching a `ConsolidationEvent.user_message_count` for that chat), which is sufficient for V3.

### 5.2 `Memory` AR model

```ruby
class Memory < ApplicationRecord
  TYPES = %w[user feedback project reference].freeze

  belongs_to :created_by_chat,         class_name: "Chat",    optional: true
  belongs_to :created_by_message,      class_name: "Message", optional: true
  belongs_to :last_updated_by_chat,    class_name: "Chat",    optional: true
  belongs_to :last_updated_by_message, class_name: "Message", optional: true

  validates :type_tag,    presence: true, inclusion: {in: TYPES}
  validates :slug,        presence: true, length: {maximum: 64},  uniqueness: {scope: :type_tag}
  validates :description, presence: true, length: {maximum: 140}
  validates :body,        presence: true
end
```

### 5.3 Cascade rules on `Chat` and `Message`

```ruby
class Chat < ApplicationRecord
  # ...existing associations...
  has_many :created_memories,      class_name: "Memory", foreign_key: "created_by_chat_id",      dependent: :nullify
  has_many :last_updated_memories, class_name: "Memory", foreign_key: "last_updated_by_chat_id", dependent: :nullify
  has_many :consolidation_events,  dependent: :destroy # already present from V2
end

class Message < ApplicationRecord
  # ...existing associations...
  has_many :created_memories,      class_name: "Memory", foreign_key: "created_by_message_id",      dependent: :nullify
  has_many :last_updated_memories, class_name: "Memory", foreign_key: "last_updated_by_message_id", dependent: :nullify
end
```

### 5.4 No other schema changes

`chats`, `messages`, `tool_calls`, `models`, `consolidation_events` — untouched. V3 adds one table and adds a handful of associations to existing models.

## 6. Components in detail

### 6.1 `V3::MemoryStore` (`app/services/v3/memory_store.rb`)

Plain Ruby service; no LLM awareness. Public API mirrors `V1::MemoryStore` so the prompt template interpolations keep their shape:

- `list(type)` → `ActiveRecord::Relation<Memory>` ordered by `slug`.
- `find(type, slug)` → `Memory | nil`.
- `upsert(type, slug, description:, body:, provenance:)` → `{memory:, created: bool}`. `provenance:` is a hash `{chat_id:, message_id:}`; on insert, stamps both `created_by_*` and `last_updated_by_*`; on replace, stamps only `last_updated_by_*`.
- `delete(type, slug)` → `true | false` (hard delete).
- `render_for_prompt` → `String`. Same format V1 produced (sections per type; each entry rendered as `## slug`, description line, body). The consolidation agent and chat agent reuse this.
- `load_all` → `Hash<Symbol, Array<Memory>>`. Used by the memories UI panel.

`upsert` runs inside a transaction with `find_or_initialize_by(type_tag:, slug:)`. On `ActiveRecord::RecordNotUnique` (concurrent insert from job + chat agent), retries once with `find_by!` + body update — the second writer becomes an updater, not a duplicate.

### 6.2 `V3::Tools::SaveMemory` (`app/tools/v3/tools/save_memory.rb`)

Same public contract as V2's `save_memory`: params `type`, `slug`, `description`, `body`. Returns `{ok: true, type:, slug:, created: bool}` on success, `{ok: true, type:, slug:, created: false, skipped: true}` on similarity short-circuit, or `{ok: false, error: "..."}` on failure. All structural-compression rules from V2 carry over:

1. **Body length cap.** Reject `body.length > 500` with `{ok: false, error: "body too long (max 500 chars); rewrite more tightly"}`.
2. **Whitespace normalization.** Collapse runs of blank lines to one, strip trailing spaces per line, trim leading/trailing blank lines.
3. **Similarity short-circuit.** If the slug exists and the normalized incoming body has Jaccard similarity ≥ 0.80 against the stored body (tokens = whitespace-split lowercase words), skip the write and return `skipped: true` without bumping `last_updated_*`.

**New in V3:** each tool instance is constructed with a `provenance:` lambda:

```ruby
V3::Tools::SaveMemory.new(provenance: -> { {chat_id: chat.id, message_id: chat.messages.where(role: "user").order(:id).last&.id} })
```

The lambda is resolved at `execute` time, not at init. For the chat agent, it returns the latest user message. For the consolidation agent's tools, the job passes a lambda bound to the boundary message id:

```ruby
V3::Tools::SaveMemory.new(provenance: -> { {chat_id: chat.id, message_id: boundary_message.id} })
```

On similarity short-circuit, provenance is **not** consulted (no write happens).

### 6.3 `V3::Tools::DeleteMemory` (`app/tools/v3/tools/delete_memory.rb`)

Same contract as V2. `{type:, slug:}` → `{ok: true, type:, slug:}` on success, `{ok: false, error: "not_found"}` otherwise. Delete has no compression semantics and doesn't consult the provenance lambda; the act of deletion is traceable via `tool_calls` and, for consolidation deletes, via the `ConsolidationEvent` row.

### 6.4 `V3::ChatAgent` (`app/agents/v3/chat_agent.rb`)

Path: `app/agents/v3/chat_agent.rb`, template at `app/agents/v3/chat_agent.prompt.md`.

Subclass of `RubyLLM::Agent`. Same shape as V2's chat agent. Differences:

- Tools list wires `V3::Tools::SaveMemory` / `V3::Tools::DeleteMemory` with provenance lambdas that close over the chat.
- Template uses `V3::MemoryStore.new.render_for_prompt` for the `%{memories}` interpolation.
- Prompt template is a copy of V2's consolidation-aware template. Unchanged wording: consolidation still runs every 15 user messages.

### 6.5 `V3::ConsolidationAgent` (`app/agents/v3/consolidation_agent.rb`)

Path: `app/agents/v3/consolidation_agent.rb`, template at `app/agents/v3/consolidation_agent.prompt.md`.

Same shape as V2's consolidation agent. Same four context blocks in the prompt; the only change is how the "inline saves during this window" block is built:

```ruby
# boundary_user_count comes from the job; the window is positions
# (boundary_user_count - 14)..boundary_user_count in user-message order.
window_message_ids = @chat.messages
                          .where(role: "user")
                          .order(:id)
                          .offset(boundary_user_count - 15)
                          .limit(15)
                          .pluck(:id)
touched = Memory.where(last_updated_by_message_id: window_message_ids)
                .or(Memory.where(created_by_message_id: window_message_ids))
```

Positional slicing (not `last(15)`) so the window stays pinned to the boundary even if the user sends more messages between enqueue and run. The boundary is the 15th user message at the time the job was enqueued; the window is messages (boundary - 14)..boundary inclusive.

This is cleaner than V2's `tool_calls` join and naturally picks up memories **touched** (not only created) in the window.

Does not use `chat_model` — the consolidation agent does not persist its exchange to `chats` / `messages`. Its side effects are DB writes via `V3::MemoryStore` plus a `ConsolidationEvent` row.

### 6.6 `V3::ConsolidateMemoriesJob` (`app/jobs/v3/consolidate_memories_job.rb`)

Signature: `perform(chat_id:, boundary_user_count:)`.

Flow (identical to V2's except where called out):

1. **Idempotency check.** If `ConsolidationEvent.find_by(chat_id:, user_message_count: boundary_user_count)` exists *and* has no `error`, return. If present with `error`, delete it before retrying.
2. **Build context.** Load the chat, the 15 user messages at positions `(boundary_user_count - 14)..boundary_user_count` + their assistant replies, memories touched in that window via the query in §6.5, and `V3::MemoryStore.new.load_all`. Positional (not `last(15)`) so new messages arriving between enqueue and run don't shift the window.
3. **Resolve boundary message.** `boundary_message = chat.messages.where(role: "user").order(:id).offset(boundary_user_count - 1).first`. This is the 15th (or 30th, 45th, ...) user message — the one that triggered the run and whose id gets stamped in provenance for all writes.
4. **Instantiate the consolidation agent** with tools wired to `provenance: -> { {chat_id: chat.id, message_id: boundary_message.id} }`.
5. **Invoke the agent.** One LLM round-trip; RubyLLM's tool-call loop runs.
6. **Aggregate.** Count `created: true` → `saves_count`; `created: false` (excluding `skipped: true`) → `updates_count`; successful `delete_memory` calls → `deletes_count`; assemble `summary_operations` JSON (same shape as V2).
7. **Persist.** `ConsolidationEvent.create!(...)`.
8. **Broadcast.** Two Turbo Streams: append the V3 consolidation chip partial to `#messages` in the chat thread, and replace the memories panel with the fresh state.
9. **Errors.** Any `RubyLLM::Error` is caught; create a `ConsolidationEvent` with `error: e.message` and broadcast a warning chip. `discard_on RubyLLM::Error` as defense in depth.

### 6.7 `V3::MessagesController#create`

Same public shape as V2's: accepts `content`, calls `V3::ChatAgent.find(chat.id).ask(content)`, renders the Turbo Stream response.

Post-ask, before rendering:

```ruby
user_count = @chat.messages.where(role: "user").count
if user_count.positive? && (user_count % 15).zero?
  V3::ConsolidateMemoriesJob.perform_later(chat_id: @chat.id, boundary_user_count: user_count)
end
```

Counter queried on demand; SQLite `COUNT` over `messages` with the existing `chat_id` index is cheap. Controller does not wait for the job; the consolidation chip and memory-panel refresh arrive via the Turbo broadcast when the job finishes.

### 6.8 `V3::ChatsController`, `V3::MemoriesController`

Near-copies of V2's equivalents, namespaced to `V3::`, with `Chat.where(version: "v3")` filters. `V3::ChatsController#create` sets `version: "v3"`.

`V3::MemoriesController` CRUDs `Memory` rows directly. Provenance handling:

- **Manual create** (`POST /v3/memories`) leaves all four provenance columns null.
- **Manual update** (`PATCH /v3/memories/:type/:slug`) sets `description` / `body` and **nullifies** `last_updated_by_chat_id` / `last_updated_by_message_id`. `created_by_*` is left alone. This way the UI can distinguish "last touched by a chat" from "last touched manually" (§8.3).
- **Manual delete** (`DELETE /v3/memories/:type/:slug`) just hard-deletes the row.

## 7. Routes

Under `/v3/...`, parallel to V1 and V2:

```ruby
namespace :v3 do
  resources :chats, only: %i[index show create destroy] do
    resources :messages, only: %i[create]
  end

  get    "memories",             to: "memories#index",  as: :memories
  post   "memories",             to: "memories#create"
  patch  "memories/:type/:slug", to: "memories#update", as: :memory,
         constraints: { type: /user|feedback|project|reference/ }
  delete "memories/:type/:slug", to: "memories#destroy",
         constraints: { type: /user|feedback|project|reference/ }
end
```

Root still redirects to `/v1/chats`. V3 is opt-in by navigating to `/v3/chats`. (V1 and V2 `namespace` blocks stay as they are.)

## 8. UI

### 8.1 Thread rendering

Same pattern as V2. `V3::ChatsController#show`:

```ruby
messages = @chat.messages.order(:created_at)
events   = @chat.consolidation_events.order(:created_at)
@timeline = (messages + events).sort_by(&:created_at)
```

`show.html.erb` dispatches per item class (`Message` → `v3/chats/_message`, `ConsolidationEvent` → `v3/chats/_consolidation_chip`).

### 8.2 Consolidation chip

Copy of V2's chip partial, under `app/views/v3/chats/_consolidation_chip.html.erb`. Same `ConsolidationEvent` fields; styling reuses the same class.

### 8.3 Memories panel — provenance caption

New in V3: the memories-panel entry partial adds a subtle caption below each entry's body:

```erb
<%# app/views/v3/memories/_entry.html.erb %>
<%= render "v3/memories/body", memory: memory %>
<div class="memory-provenance muted">
  <%= memory_provenance_label(memory) %>
</div>
```

Helper `memory_provenance_label(memory)` (in `app/helpers/v3/memories_helper.rb`) returns one of:

- **"Created manually"** — both `created_by_chat_id` and `last_updated_by_chat_id` are null (manual create, never touched by a chat).
- **"Created in *<chat title>*"** — `created_by_chat_id` non-null and `last_updated_by_chat_id` points at the same chat (or is null from a later manual edit of a memory that was never touched by a different chat).
- **"Created in *<A>* · Updated in *<B>*"** — both columns non-null, different chats, both live.
- **"Created in *<A>* · Updated manually"** — `created_by_chat_id` non-null, `last_updated_by_chat_id` null (manual edit after a chat created the entry nullifies `last_updated_*`; see §6.8).
- **"Created manually · Updated in *<B>*"** — `created_by_chat_id` null but `last_updated_by_chat_id` non-null (user created the entry manually, a chat later updated it).
- **"Source chat deleted"** — a provenance FK column is non-null but the association returns nil (chat was destroyed, FK nullified).

Chat titles in all cases link to `v3_chat_path(chat)`.

Styling is additive in `app/assets/stylesheets/v3.css`: a new `.memory-provenance` selector renders small and muted. V2 stylesheet rules for bubbles, panel, and chip are reused unchanged where possible.

### 8.4 Live update

Turbo broadcasts from the consolidation job append the chip to `#messages` and replace `#memories-panel`. From the user's view, both transcript and right-hand panel update without reload. Same mechanism as V2.

## 9. Error handling

### 9.1 Concurrent writes to the same slug

Chat agent (foreground) and consolidation agent (background job) can both try to upsert the same `(type_tag, slug)`. Protection layers:

- Unique index on `(type_tag, slug)` rejects a concurrent double-insert at the DB level.
- `V3::MemoryStore#upsert` runs inside a transaction with `find_or_initialize_by`. On `ActiveRecord::RecordNotUnique`, retry once with `find_by!` + body update — second writer becomes an updater.
- SQLite WAL (Rails 8 default) serializes writes; single-user load keeps contention negligible.

### 9.2 Chat or message deleted while provenance still references it

`dependent: :nullify` on the reverse associations (see §5.3) sets the FK columns to null. Memory row survives. UI renders "Source chat deleted" via the helper in §8.3.

### 9.3 Consolidation agent saves a slug the user just deleted via UI

Race between `V3::MemoriesController#destroy` and the running job. Outcome: the job's `save_memory` tool call re-creates the row. Provenance is stamped to the boundary user message. User sees the memory reappear. Acceptable in V3; can revisit with optimistic locking if this proves annoying in practice.

### 9.4 Consolidation LLM failure

Job declares `discard_on RubyLLM::Error` as defense in depth. The job wraps the agent call in `rescue RubyLLM::Error`, creates a `ConsolidationEvent` with `error:` populated, broadcasts the failure chip, and returns normally. Each boundary is an independent run — a failed consolidation at message 15 is not retried until the user hits message 30.

### 9.5 Tool failure during consolidation

Structured errors (`{ok: false, error: ...}`) are returned to the agent and do not raise. The agent may adapt. The job counts any tool call that returned `ok: true` and ignores errored ones. Each tool call is its own atomic DB transaction via `V3::MemoryStore#upsert`.

### 9.6 Inline save failure

Unchanged from V2's behavior. V3's tools return structured errors the same way; the chat agent can retry with corrected args or surface the error to the user.

### 9.7 Job enqueue racing with controller response

`perform_later` is enqueue-then-return; by the time the controller renders the Turbo Stream, the job is durably in Solid Queue. If the job runs immediately and broadcasts before the controller response reaches the browser, Turbo has already connected to the stream via `turbo_stream_from` in the show view, so the broadcast is received correctly. No ordering issue.

### 9.8 Chat deleted while job is pending

Job's first action is `Chat.find_by(id: chat_id)`; nil → return silently. `consolidation_events` cascade-destroys with the chat, so no orphans. Memories created/updated by previous runs of the same chat have their provenance FKs nullified (§5.3); they survive.

### 9.9 Missing Gemini key

Handled at boot + at controller boundary, same as V1/V2. No V3-specific change.

## 10. Testing

Same framework and shape as V1/V2 (Minitest + Capybara). `RubyLLMStub.script(V3::ChatAgent) { ... }` and `RubyLLMStub.script(V3::ConsolidationAgent) { ... }` coexist with the V1/V2 scripts; scripted turns are per-agent-class with no interference.

### 10.1 Unit

- `test/models/memory_test.rb` — `type_tag` inclusion validation, `slug`/`description` length validations, uniqueness on `(type_tag, slug)`, `dependent: :nullify` on chat/message deletion.
- `test/services/v3/memory_store_test.rb` — `upsert` inserts with provenance on create; bumps only `last_updated_*` on replace; `delete` hard-deletes; `render_for_prompt` shape matches V1's; `RecordNotUnique` retry path recovers.
- `test/tools/v3/save_memory_test.rb` — all V2 behaviors (length cap, whitespace normalization, similarity short-circuit) + provenance stamped from the lambda at execute time.
- `test/tools/v3/delete_memory_test.rb` — smoke.
- `test/jobs/v3/consolidate_memories_job_test.rb` — idempotency on `(chat_id, boundary_user_count)`, provenance lambda resolves to the boundary message, error path persists `error:`, happy path persists counts, broadcasts Turbo Streams.
- `test/agents/v3/chat_agent_test.rb`, `test/agents/v3/consolidation_agent_test.rb` — tools list (with provenance lambdas wired), instructions interpolation.

### 10.2 Integration (controllers)

- `V3::ChatsControllerTest`, `V3::MessagesControllerTest` — near-copies of V2's.
- `V3::MemoriesControllerTest` — CRUD round-trips via `V3::MemoryStore`; manual creates and updates leave provenance columns null.
- `V3::MessagesControllerTest` additionally: after the 15th user message, assert `V3::ConsolidateMemoriesJob` is enqueued with the right args; after the 16th, nothing enqueues; at the 30th, fires again.

### 10.3 System (one golden path)

- `test/system/v3/chat_flow_test.rb` — new V3 chat → 15 user messages with stubbed replies → the 15th triggers the job → scripted consolidation agent produces a known set of tool calls → assert chip appears with correct counts, memories panel reflects the new state, provenance caption renders with a link to the chat.

Verification command: `bin/rails test && bin/rails test:system`.

## 11. Configuration

- No new credentials (reuses V1's Gemini key).
- No new initializers.
- No equivalent of `config.x.memory_bank.v1_root` needed; V3 doesn't touch the filesystem.
- Solid Queue's `default` queue, same as V2.

## 12. Open items / deferred to V4

- Embeddings + semantic retrieval (the natural unlock once DB-backed storage is in place).
- Full event log for memory writes (row-level pointers are enough for V3; an event log can be layered on later without migrating existing columns).
- Per-chat scoped memories.
- Multi-user support / user-scoped memory namespaces.
- JSON API / auth.
- Optimistic locking between UI deletes and in-flight consolidation runs (§9.3).

## 13. Glossary

- **Provenance** — the `created_by_*` and `last_updated_by_*` FK columns on a memory row. Points at the chat and message that last caused the write.
- **Boundary message** — the Nth user message in a chat where N is a positive multiple of 15. Its id is stamped as `*_by_message_id` for any memory a consolidation run writes.
- **Source chat deleted** — the UI state where a memory row's provenance FK column is non-null but the associated chat was destroyed (FK nullified).
- **Similarity short-circuit** — V2-era behavior carried into V3: `save_memory` skips the write (and does not bump `last_updated_*`) when the incoming body has Jaccard similarity ≥ 0.80 to the stored body.
- **Inline save** — a `save_memory` / `delete_memory` tool call made by `V3::ChatAgent` during normal conversation, distinct from calls made by the consolidation agent.
