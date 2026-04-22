# Memory Bank — V2 Design

**Status:** Draft, awaiting user review
**Author:** João Malheiros (with Claude)
**Date:** 2026-04-22
**Scope:** Version 2 of the Memory Bank chat app. Additive; ships parallel to V1.

---

## 1. Purpose

Change *when* memories get saved and *what* the tool does before writing. V1's chat agent can call `save_memory` on any turn, and the tool upserts the body verbatim. V2 introduces:

1. A **periodic consolidation pass** that runs every 15 user messages per chat, via a separate agent in a background job. The pass reviews the window + current memory state and reworks memory via tool calls.
2. **Structural compression** on inline saves — body length cap, whitespace normalization, and a near-duplicate short-circuit so the agent can't churn the store by re-saving barely-different bodies.

The chat agent keeps its ability to call `save_memory` inline (nothing is lost to a short chat), but the consolidation pass is where heavy compression and cross-entry consolidation happen.

## 2. Non-goals (V2)

- No embeddings, semantic retrieval, or RAG. (Still deferred to a later version.)
- No user approval step for consolidation changes. (Lightweight version may land as V2.1 if consolidation proves too aggressive in practice.)
- No changes to the four memory types, the Markdown file layout, or the V1 storage layer. `V1::MemoryStore` is reused unchanged.
- No touching V1. V1 chats keep using V1 tools, agent, routes, controllers, and views.
- No JSON API, multi-user support, or authentication.
- No consolidation across chats — the window is scoped to the current chat.

## 3. Relationship to V1

V2 is purely additive. V1 continues to work exactly as today:

- `/v1/...` routes, controllers, agent, tools, views — **unchanged**.
- `V1::MemoryStore` — **reused as-is**. Memory file layout on disk is unchanged; V1 and V2 read/write the same `storage/memory/*.md` files.
- `chats.version` column — existing V1 chats keep `version = "v1"`. New chats created via `/v2/...` get `version = "v2"`. The column was introduced in V1 precisely to support this split.

Existing V1 chats cannot be "upgraded" to V2 mid-conversation. Their consolidation count would be retroactively out of sync (the 15-boundary is defined as a count from the chat's start, not from the moment V2 was enabled), and their agent's system prompt is tied to V1's template. The user can start a new V2 chat whenever they want the new behavior.

## 4. High-level architecture

Four new components sit alongside V1's:

| Component | Role |
|---|---|
| `V2::ChatAgent` | Subclass of `RubyLLM::Agent`. Same shape as V1's chat agent but points at V2 tools. Its prompt tells the LLM that consolidation will run every 15 user messages, so inline saves should stay focused. |
| `V2::Tools::SaveMemory` / `V2::Tools::DeleteMemory` | `RubyLLM::Tool` subclasses. Save enforces structural compression (length cap, whitespace normalization, similarity short-circuit). Delete is the same contract as V1 except for the namespace. Both used by `V2::ChatAgent` and `V2::ConsolidationAgent`. |
| `V2::ConsolidationAgent` | Subclass of `RubyLLM::Agent`. Given the last 15 user messages + their assistant replies, current memory state, and inline saves made during the window. Reworks memory via the same V2 tools. |
| `V2::ConsolidateMemoriesJob` | ActiveJob on Solid Queue. Enqueued by `V2::MessagesController` when the user-message count is a positive multiple of 15. Runs the consolidation agent, persists a `ConsolidationEvent`, broadcasts Turbo Streams. |

Reused from V1:
- `V1::MemoryStore` — unchanged. `V2::Tools` call it directly.
- `Chat` / `Message` / `ToolCall` / `Model` AR models from RubyLLM.
- The `RubyLLMStub` test harness (extended to support scripting both V2 agents).

New persistence: one table, `consolidation_events` (below).

## 5. Memory taxonomy and file layout

Unchanged from V1. Four types (`user`, `feedback`, `project`, `reference`), one file each under `storage/memory/`, same entry format (`## <slug>` + Description/Saved/Updated metadata + body). V2 is a behavior change on top of the V1 data model, not a storage change.

## 6. Data model changes

### 6.1 New table: `consolidation_events`

```ruby
class CreateConsolidationEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :consolidation_events do |t|
      t.references :chat, null: false, foreign_key: true
      t.integer    :user_message_count, null: false
      t.integer    :saves_count,        null: false, default: 0
      t.integer    :updates_count,      null: false, default: 0
      t.integer    :deletes_count,      null: false, default: 0
      t.json       :summary_operations, null: false, default: []
      t.text       :error
      t.timestamps
    end
    add_index :consolidation_events, [:chat_id, :user_message_count], unique: true
    add_index :consolidation_events, [:chat_id, :created_at]
  end
end
```

Fields:

- `user_message_count` — the boundary that triggered this event (15, 30, 45, ...). Unique per chat (idempotency key).
- `saves_count` / `updates_count` / `deletes_count` — aggregate counts for the chat-thread chip. Exact rule is defined in §7.3: `saves` = new slug created; `updates` = existing slug replaced (similarity short-circuits are *not* counted — they're not user-meaningful); `deletes` = `delete_memory` calls that removed a slug.
- `summary_operations` — JSON array, one object per op: `{op: "save" | "update" | "delete", type: "user" | "feedback" | "project" | "reference", slug: "<slug>"}`. Used by the chip tooltip.
- `error` — populated if the job raised. Chip renders in a warning state.

### 6.2 No other schema changes

`chats`, `messages`, `tool_calls`, `models` — untouched. V1's `chats.version` column already segregates V1 and V2 chats.

## 7. Components in detail

### 7.1 `V2::Tools::SaveMemory`

Path: `app/tools/v2/tools/save_memory.rb` (mirroring V1's autoload pattern where `app/tools/v2/tools/` maps to the `V2::Tools::*` namespace).

Same public contract as V1's `save_memory`: params `type`, `slug`, `description`, `body`. Returns `{ok: true, type:, slug:, created: bool}` on success or `{ok: false, error: "..."}` on failure. Adds three behaviors:

1. **Body length cap.** Reject `body.length > 500` with `{ok: false, error: "body too long (max 500 chars); rewrite more tightly"}`. The LLM sees the error and can retry with a shorter version.
2. **Whitespace normalization.** On accepted bodies: collapse runs of blank lines to one, strip trailing spaces per line, trim leading/trailing blank lines. Non-destructive — only whitespace.
3. **Similarity short-circuit.** If a slug already exists and the (normalized) incoming body has Jaccard similarity ≥ 0.80 against the stored body (tokens = whitespace-split lowercase words), return `{ok: true, type:, slug:, created: false, skipped: true}` without calling `MemoryStore#upsert`. Prevents churn from the agent re-saving barely-different bodies. `updated_at` is not bumped.

Description and slug also get whitespace normalization and length sanity (description ≤ 140 chars, slug 1–64 chars as in V1). `description` rejection keeps V1's error message shape.

### 7.2 `V2::Tools::DeleteMemory`

Same contract as V1. `{type:, slug:}` → `{ok: true, type:, slug:}` on success, `{ok: false, error: "not_found"}` otherwise. Only the namespace changes; delete has no compression semantics.

Kept as a separate class (not aliased to V1's) so V2 can evolve independently.

### 7.3 Accounting for the consolidation event

The consolidation agent's tool calls go through `V2::Tools::*`, which return one of:

- `{ok: true, created: true}` — agent added a new slug.
- `{ok: true, created: false}` (and not `skipped`) — agent replaced an existing slug's body.
- `{ok: true, created: false, skipped: true}` — similarity short-circuit; no-op.
- `{ok: false, error: ...}` — rejected; not counted.

The job aggregates these into the `ConsolidationEvent`:

- `saves_count` = count of `created: true`.
- `updates_count` = count of `created: false` (excluding `skipped: true`). Skipped similarity short-circuits do not appear in the chip — they're not meaningful to the user.
- `deletes_count` = count of successful `delete_memory` calls.

### 7.4 `V2::ChatAgent`

Path: `app/agents/v2/chat_agent.rb`, template at `app/agents/v2/chat_agent.prompt.md`.

Same shape as V1's chat agent. Differences:

- Tools: `V2::Tools::SaveMemory`, `V2::Tools::DeleteMemory`.
- Prompt template adds a paragraph explaining consolidation: "A separate consolidation pass runs every 15 user messages and will review/compress what you've saved. Keep inline `save_memory` calls focused — one memory per clear fact. Don't try to pre-compress or re-save the same fact; the consolidation pass handles it."
- Points at `Chat` for `chat_model` the same way V1 does.

### 7.5 `V2::ConsolidationAgent`

Path: `app/agents/v2/consolidation_agent.rb`, template at `app/agents/v2/consolidation_agent.prompt.md`.

Subclass of `RubyLLM::Agent`. Same tool set as V2 chat agent. Separate system prompt tuned for batch review:

The prompt template interpolates four blocks:

1. **Current memory state** — output of `V1::MemoryStore#render_for_prompt` (reused as-is).
2. **Window transcript** — the last 15 user messages + their assistant replies for this chat, as `role: content` lines. Tool-role messages are omitted.
3. **Inline saves during this window** — the `save_memory` / `delete_memory` tool calls made by the chat agent during the 15-message window, pulled by joining `tool_calls → messages` and filtering by `messages.chat_id` + the message ID range. Explicitly labeled so the consolidation agent knows which entries came from this window.
4. **Current boundary** — e.g. "You are running at user message 45."

Prompt instruction shape:

> Review the transcript against the current memory. Your goal is a compact, accurate memory store. You may:
> - `save_memory(slug)` to add a new entry or replace an existing one with a tighter/corrected body.
> - `delete_memory(slug)` to remove entries the transcript has invalidated or that duplicate another entry.
>
> Do not delete an existing entry unless the transcript explicitly contradicts it or the user asked to forget it. Updating or adding entries to consolidate what the window taught you is fine.
>
> Prefer fewer, sharper entries over many noisy ones.

Does not use `chat_model` — the consolidation agent does not persist its exchange to the `chats` / `messages` tables. It's a throwaway LLM call whose side effects are memory-file writes plus a `ConsolidationEvent` row.

### 7.6 `V2::ConsolidateMemoriesJob`

Path: `app/jobs/v2/consolidate_memories_job.rb`. Queue: `default` on Solid Queue.

Signature: `perform(chat_id:, boundary_user_count:)`.

Flow:

1. **Idempotency check.** If `ConsolidationEvent.find_by(chat_id:, user_message_count: boundary_user_count)` exists *and* has no `error`, return. If present with an `error`, delete it before retrying (so the unique index doesn't conflict).
2. **Build context.** Load the chat, the last 15 user messages + their assistant replies, the tool calls made by the chat agent in that message range, and `V1::MemoryStore.new.load_all`.
3. **Invoke the consolidation agent.** Run `V2::ConsolidationAgent.new.chat(<interpolated context>).ask(<user-role instruction>)` or equivalent — the exact RubyLLM API call is settled during implementation, but the shape is: one LLM round-trip, the agent's tool-call loop executes, tools return their structured results.
4. **Aggregate.** Count saves/updates/deletes from the tool-call results; assemble `summary_operations` JSON.
5. **Persist.** `ConsolidationEvent.create!(...)`.
6. **Broadcast.** Two Turbo Streams: append the consolidation chip partial to `#messages` in the chat thread (`Turbo::StreamsChannel.broadcast_append_to(dom_id(chat), target: "messages", partial: "v2/chats/consolidation_chip", locals: {event:})`), and replace the memories panel with the fresh state (`broadcast_replace_to(dom_id(chat), target: "memories-panel", partial: "v2/memories/panel", ...)`).
7. **Errors.** Any `RubyLLM::Error` is caught; the job creates a `ConsolidationEvent` with `error: e.message` and broadcasts a "consolidation failed" chip. Tool execution errors inside the agent's loop don't raise — V2 tools return structured errors; the agent can retry — so they don't bubble up.

### 7.7 `V2::MessagesController#create`

Same public shape as V1's: accepts `content`, calls `V2::ChatAgent.find(chat.id).ask(content)`, renders the Turbo Stream response.

Post-ask, before rendering the response:

```ruby
user_count = @chat.messages.where(role: "user").count
if user_count.positive? && (user_count % 15).zero?
  V2::ConsolidateMemoriesJob.perform_later(chat_id: @chat.id, boundary_user_count: user_count)
end
```

Counter is queried on demand. SQLite `COUNT` over `messages` with the existing `chat_id` index is O(log n) scans. No cache to maintain.

The controller does not wait for the job; the Turbo Stream response renders immediately. The consolidation chip and memory-panel refresh arrive later via the broadcast channel when the job finishes.

### 7.8 `V2::ChatsController`, `V2::MemoriesController`

Near-copies of the V1 equivalents, namespaced to `V2::`, with `Chat.where(version: "v2")` filters. Create sets `version: "v2"`. The memories controller can be a straight rename of V1's — it manipulates `V1::MemoryStore` directly and is version-agnostic.

Views are duplicated under `app/views/v2/`. No attempt to share partials between V1 and V2; copy-paste is cheaper than the abstraction, and V2 views diverge in one concrete way (the timeline merges messages with consolidation events).

## 8. Routes

Under `/v2/...`, parallel to V1. Root stays `/v1/chats` (no change) — V2 is opt-in. A new `/v2/chats` route exists but you navigate to it explicitly.

```ruby
namespace :v2 do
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

(The V1 `namespace :v1` block stays exactly as it is.)

## 9. UI — consolidation chip

### 9.1 Thread rendering

`V2::ChatsController#show` builds a merged timeline in place of the flat `@messages` list:

```ruby
messages = @chat.messages.order(:created_at)
events   = @chat.consolidation_events.order(:created_at)
@timeline = (messages + events).sort_by(&:created_at)
```

The `show.html.erb` iterates `@timeline` and dispatches to the right partial per item class (`Message` → `v2/chats/_message`, `ConsolidationEvent` → `v2/chats/_consolidation_chip`).

### 9.2 Chip partial

```erb
<div class="consolidation-chip" id="<%= dom_id(event) %>"
     data-summary='<%= event.summary_operations.to_json %>'>
  <% if event.error %>
    — Memory consolidation failed at message <%= event.user_message_count %> —
  <% else %>
    — Memory consolidated at message <%= event.user_message_count %> —
    <%= event.saves_count %> added · <%= event.updates_count %> updated · <%= event.deletes_count %> removed
  <% end %>
</div>
```

Styling is additive in `app/assets/stylesheets/v2.css`: a new `.consolidation-chip` selector renders as a centered, low-contrast row, visually distinct from message bubbles. The rest of `v1.css` is referenced unchanged (so bubbles and the memories panel keep their styling).

A hover/focus tooltip reveals `summary_operations` as a small list. This uses the browser-native `title` attribute (no new Stimulus controller needed).

### 9.3 Live update

When the job's broadcasts arrive, Turbo appends the chip to `#messages` and replaces `#memories-panel`. From the user's perspective, both the transcript and the right-hand panel update without a reload.

## 10. Error handling

### 10.1 Consolidation LLM failure

Job declares `discard_on RubyLLM::Error` so ActiveJob's default retry-on-exception behavior doesn't loop. The job wraps the agent call in a `rescue RubyLLM::Error`, creates a `ConsolidationEvent` with `error:` populated, broadcasts the failure chip, and returns normally (so the `discard_on` path isn't even needed under normal operation — it's defense in depth against unexpected raises outside the rescue).

Each boundary (15, 30, 45, ...) is an independent run; a failed consolidation at message 15 is not retried until the user sends more messages and hits message 30. Rationale: a persistent Gemini outage would otherwise queue retries indefinitely, and the next boundary's window overlaps heavily with the failed one anyway.

### 10.2 Tool failure during consolidation

Structured errors (`{ok: false, error: ...}`) are returned to the agent and do not raise. The agent may or may not adapt. The job counts any tool call that returned `ok: true` and ignores errored ones. No partial write-back — each tool call is its own atomic file write via `V1::MemoryStore#upsert`.

### 10.3 Chat-agent inline save failure

Unchanged from V1's behavior. V2's tools return structured errors the same way V1's do. The chat agent can retry with corrected args or surface the error to the user.

### 10.4 Job enqueue racing with controller response

`perform_later` is enqueue-then-return; by the time the controller renders the Turbo Stream, the job is durably in Solid Queue. If the job runs immediately on the worker and broadcasts before the controller response reaches the browser, Turbo will have already connected to the stream via `turbo_stream_from` in the show view, so the broadcast is received correctly. No ordering issue.

### 10.5 Chat deleted while job is pending

Job first action is `Chat.find_by(id: chat_id)`; if nil, return silently. No orphaned `ConsolidationEvent` rows because `consolidation_events.chat_id` has a foreign key with no cascade — but the chat deletion is a destroy, which destroys dependent events (add `has_many :consolidation_events, dependent: :destroy` to `Chat`).

## 11. Testing

Same framework and shape as V1. `RubyLLMStub` is extended to support both V2 agents independently.

### 11.1 Unit

- `test/tools/v2/tools/save_memory_test.rb` — body length cap, whitespace normalization, similarity short-circuit (identical body, 90% overlap, 50% overlap, new slug). Borrow V1's shape.
- `test/tools/v2/tools/delete_memory_test.rb` — smoke test only (contract is V1's).
- `test/jobs/v2/consolidate_memories_job_test.rb` — idempotency on `(chat_id, boundary_user_count)`, error path persists event with `error:`, happy path persists counts, broadcasts Turbo Streams (assert via `Turbo::StreamsChannel.expects(:broadcast_...)` or stubbed channel).
- `test/agents/v2/chat_agent_test.rb`, `test/agents/v2/consolidation_agent_test.rb` — tools list, model, instructions interpolation.

### 11.2 Integration (controllers)

- `V2::ChatsControllerTest`, `V2::MemoriesControllerTest` — near-copies of the V1 tests.
- `V2::MessagesControllerTest` — after the 15th user message, assert `V2::ConsolidateMemoriesJob` is enqueued with the right args; after the 16th, nothing enqueues; at the 30th, fires again.

### 11.3 System (one golden path)

- `test/system/v2/chat_flow_test.rb` — new chat → send 15 user messages (stub returns a boring reply each time; no tool calls) → the 15th triggers the job → the job's scripted consolidation agent produces a known set of tool calls → assert the chip appears with the right counts, memories panel reflects the new state.

### 11.4 Stub extensions

- `RubyLLMStub.script(V2::ChatAgent) { ... }` and `RubyLLMStub.script(V2::ConsolidationAgent) { ... }` coexist. Scripted turns are per-agent-class; no interference between them. Tests that run the job directly only need to script the consolidation agent.

Verification command: `bin/rails test && bin/rails test:system`.

## 12. Configuration

- No new credentials required (reuses V1's Gemini key).
- No new initializers.
- `config.x.memory_bank.v1_root` is reused — V1 and V2 write to the same directory.
- Job queue: Solid Queue's existing `default` queue. No new queue config needed. (If consolidation load ever matters, we can route to a dedicated queue later.)

## 13. Open items / deferred to V3

- Embeddings + semantic retrieval.
- User approval step for consolidation changes (V2.1 candidate if consolidation proves too aggressive).
- Multi-user support with user-scoped memory roots.
- JSON API.
- Authentication.
- Configurable consolidation cadence (per-chat override of the 15 constant).

## 14. Glossary

- **Boundary** — a user-message count that is a positive multiple of 15. Triggers consolidation.
- **Window** — the 15 user messages (and their assistant replies) preceding a boundary.
- **Inline save** — a `save_memory` / `delete_memory` tool call made by the chat agent during normal conversation, distinct from calls made by the consolidation agent.
- **Consolidation event** — a `ConsolidationEvent` DB row representing one consolidation run, plus its chat-thread chip.
- **Similarity short-circuit** — the V2 `save_memory` behavior that skips the write when the incoming body is near-identical (Jaccard ≥ 0.80) to the stored body.
