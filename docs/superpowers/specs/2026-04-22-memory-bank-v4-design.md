# Memory Bank — V4 Design

**Status:** Draft, awaiting user review
**Author:** João Malheiros (with Claude)
**Date:** 2026-04-22
**Scope:** Version 4 of the Memory Bank chat app. Additive; ships parallel to V1, V2, and V3.

---

## 1. Purpose

V4 flips how memory content enters the agent's system prompt. In V3, every memory's full body is rendered into the prompt on every turn via `V3::MemoryStore#render_for_prompt`. That cost is paid on every turn regardless of whether any memory is relevant, and it grows linearly with the size of the store.

V4 replaces this with a **lean index + on-demand fetch** model:

- The chat agent sees only a compact per-memory listing: `type`, `slug`, `description`, recency stamp. No bodies.
- A new `load_memory(type, slug)` tool lets the agent fetch a single memory's full body when it decides one is relevant.
- The consolidation agent keeps a hybrid view: full bodies for memories **touched** in the 15-message window (because its job is dedup/merge), a lean index of everything else, and the same `load_memory` tool to pull bodies on demand.

V4 is additive and minimal-parallel. It reuses the V3 schema, `Memory` model, `V3::MemoryStore`, `V3::Tools::SaveMemory`, `V3::Tools::DeleteMemory`, `V3::MemoriesController`, and the `ConsolidationEvent` chip partial. It introduces a new `V4::` namespace only for the agent layer (chat agent, consolidation agent, job, tool, and the two chat-facing controllers).

## 2. Non-goals (V4)

- **No schema changes.** V4 runs against the V3 `memories` table verbatim.
- **No embeddings, semantic retrieval, or vector indexes.** The agent retrieves by exact `(type, slug)` only. Deferred to V5+.
- **No keyword or FTS search over bodies.** Deferred.
- **No `load_memories` batch tool.** Single-fetch only (`load_memory(type, slug)` per memory); RubyLLM parallelizes multiple tool calls within one assistant turn, so the wall-clock cost of fetching N memories is one round-trip regardless of how many.
- **No changes to V1, V2, or V3 chats.** Their routes, controllers, agents, tools, and views remain untouched and frozen.
- **No changes to the memories UI panel or provenance captions.** V4 chats link to the existing `/v3/memories` panel and see the same provenance labels.
- **No migration or "upgrade" of V3 chats to V4.** Version tagging is permanent per chat; new chats opt in by visiting `/v4/chats`.
- **No index cap, top-N filtering, or recency-based truncation.** The index always contains every memory in the store. Assumes single-user, low-to-medium volume. Revisit in V5 if stores grow past a few hundred entries.
- **No cross-turn cache of loaded bodies.** Each turn rebuilds the system prompt fresh from the current DB state. Prior-turn tool-call results remain in RubyLLM's conversation history, so in practice the agent already has recently-loaded bodies without re-fetching.
- **No auth, multi-user support, or JSON API.**

## 3. Relationship to V1, V2, and V3

V4 is purely additive. V1, V2, and V3 continue to work exactly as today:

- `/v1/...`, `/v2/...`, `/v3/...` routes, controllers, agents, tools, views — **unchanged**.
- `V1::MemoryStore`, `V2::Tools::*`, `V3::Tools::*`, `V3::ChatAgent`, `V3::ConsolidationAgent`, `V3::ConsolidateMemoriesJob` — **unchanged**.
- `memories` table and `Memory` model — **unchanged**. V4 reads and writes through them via `V3::MemoryStore`.
- `chats.version` column — existing V1/V2/V3 chats keep their values; new chats created via `/v4/chats` get `version = "v4"`.

Existing V3 chats cannot be "upgraded" to V4 — they continue to run through `V3::ChatAgent` with full-bodies prompts. Users who want V4 behavior start a new chat under `/v4/chats`. Memories themselves are shared across versions (single table, single store); a memory saved in a V3 chat appears in a V4 chat's index, and vice versa.

The `ConsolidationEvent` model and table are **reused** by V4. V4 consolidation runs write rows into the same `consolidation_events` table; the V3 chip partial is rendered directly by V4's show page (no V4 copy).

`V3::MemoryStore` gains two small additions — `render_index_for_prompt` and `render_subset_for_prompt` — used only by V4. Existing `render_for_prompt` is untouched and V3 callers are unaffected.

## 4. High-level architecture

Components (all under a new `V4::` namespace except where noted):

| Component | Role |
|---|---|
| `V4::Tools::LoadMemory` | New `RubyLLM::Tool` subclass. Params: `type`, `slug`. Returns `{ok: true, body: "..."}` or `{ok: false, error: "not_found" \| "invalid type"}`. Stateless (no provenance lambda). |
| `V4::ChatAgent` | `RubyLLM::Agent` subclass. Tools: `V4::Tools::LoadMemory` + `V3::Tools::SaveMemory` + `V3::Tools::DeleteMemory`. Prompt interpolates a **lean index** (`render_index_for_prompt`) instead of full bodies. |
| `V4::ConsolidationAgent` | Plain Ruby class wrapping a `RubyLLM::Agent`. Same three tools as `V4::ChatAgent`. Prompt interpolates full bodies for memories **touched** in the 15-window, plus a lean index of everything else. |
| `V4::ConsolidateMemoriesJob` | ActiveJob on Solid Queue. Same signature and flow as `V3::ConsolidateMemoriesJob`; instantiates `V4::ConsolidationAgent` and broadcasts to the V4 chat thread. |
| `V4::ChatsController` | Near-copy of `V3::ChatsController`. Scopes to `Chat.where(version: "v4")`; `#create` sets `version: "v4"` and initializes chats against `V4::ChatAgent`. |
| `V4::MessagesController` | Near-copy of `V3::MessagesController`. Dispatches to `V4::ChatAgent`; enqueues `V4::ConsolidateMemoriesJob` on the 15-user-message boundary. |

Reused from V3 unchanged:

- `memories` table, `Memory` AR model, provenance cascades (`dependent: :nullify`).
- `V3::Tools::SaveMemory`, `V3::Tools::DeleteMemory` (including provenance-lambda wiring and structural-compression rules).
- `V3::MemoryStore` (two methods added; no V4 copy).
- `V3::MemoriesController` + views + routes (`/v3/memories/...`). V4 chats link here for the memories panel.
- `ConsolidationEvent` model + table; chip partial at `app/views/v3/chats/_consolidation_chip.html.erb` rendered directly from V4's show page.
- `Chat` / `Message` / `ToolCall` / `Model` AR models.
- `RubyLLMStub` test harness (extended to script `V4::ChatAgent` and `V4::ConsolidationAgent`).

New persistence: none.

## 5. Components in detail

### 5.1 Additions to `V3::MemoryStore`

Two new public methods are added to `app/services/v3/memory_store.rb`. Existing methods (`list`, `find`, `upsert`, `delete`, `render_for_prompt`, `load_all`) are untouched.

```ruby
# Lean one-line-per-memory listing, grouped by type, alphabetized within type.
# Used by V4 chat agent and V4 consolidation agent (for untouched subset).
#
# exclude_ids: optional array of Memory ids to omit (used by the consolidation
#   agent to render everything NOT in the touched set).
#
# Returns a String. Format (illustrative):
#
#   ## user
#   - joao_role — Senior developer working on CM42 AI projects (updated 2d ago)
#   - ...
#
#   ## feedback
#   - no_mocks_in_integration — Don't mock DB in tests ... (updated 3h ago)
#   - ...
def render_index_for_prompt(exclude_ids: [])
```

```ruby
# Full-bodies rendering of a given subset, grouped by type.
# Used by V4 consolidation agent for the "touched in this window" block.
#
# subset: an ActiveRecord::Relation<Memory> or an Array<Memory>.
#
# Returns a String in the same format as render_for_prompt, but scoped
# to the provided subset.
def render_subset_for_prompt(subset)
```

Recency stamp format in `render_index_for_prompt`: `(updated Nm ago)` / `(updated Nh ago)` / `(updated Nd ago)` / `(updated just now)`, computed from `updated_at` relative to `Time.current`. No absolute timestamps in the prompt.

### 5.2 `V4::Tools::LoadMemory` (`app/tools/v4/tools/load_memory.rb`)

Standard `RubyLLM::Tool` subclass.

**Params:**
- `type` — one of `user`, `feedback`, `project`, `reference`.
- `slug` — string up to 64 chars.

**Returns:**
- `{ok: true, body: "..."}` on success.
- `{ok: false, error: "not_found"}` if no `Memory` row matches `(type_tag: type, slug: slug)`.
- `{ok: false, error: "invalid type; must be one of: user, feedback, project, reference"}` if `type` is not in `Memory::TYPES`.

**Notes:**
- Returns body only. Description, provenance, and timestamps are **not** included (the agent already saw the description in the lean index; provenance is distracting signal for the agent's reasoning).
- Read-only. No provenance lambda. No side effects.
- `tool_calls` table records each invocation (same as `save_memory` / `delete_memory`), giving a complete audit trail of which bodies the agent fetched in each turn.

### 5.3 `V4::ChatAgent` (`app/agents/v4/chat_agent.rb`)

Subclass of `RubyLLM::Agent`. Mirrors `V3::ChatAgent`'s structure.

**Tools:**
```ruby
tool V4::Tools::LoadMemory.new
tool V3::Tools::SaveMemory.new(
  provenance: -> {
    {chat_id: chat.id, message_id: chat.messages.where(role: "user").order(:id).last&.id}
  }
)
tool V3::Tools::DeleteMemory.new
```

**Prompt template** at `app/agents/v4/chat_agent.prompt.md`. Copy of V3's template with two changes:

1. The `%{memories}` interpolation (full bodies) becomes `%{memory_index}` (lean index via `V3::MemoryStore.new.render_index_for_prompt`).
2. A new "Reading memories" section is inserted directly after the index:

   ```markdown
   ## Reading memories

   You have persistent memory across conversations. The index above shows every
   memory's type, slug, short description, and recency. Bodies are NOT included —
   you must fetch them on demand.

   When a user turn touches on something you think a memory covers:

   1. Find the (type, slug) in the index above.
   2. Call `load_memory(type: "...", slug: "...")` to read the body.
   3. Use the body in your reply.

   Do not answer from the description alone — descriptions are summaries, not
   sources. If the index shows a memory that could be relevant, load it before
   answering. If nothing in the index looks relevant, say so.
   ```

All other sections ("Writing memories", four type definitions, compression rules, 500-char cap, "Consolidation" section) are copied from V3's template unchanged.

### 5.4 `V4::ConsolidationAgent` (`app/agents/v4/consolidation_agent.rb`)

Plain Ruby class wrapping an inner `RubyLLM::Agent` (same pattern as `V3::ConsolidationAgent`). Tools are identical to `V4::ChatAgent`'s, but with the provenance lambda bound to the boundary user message:

```ruby
tool V4::Tools::LoadMemory.new
tool V3::Tools::SaveMemory.new(
  provenance: -> { {chat_id: chat.id, message_id: boundary_message_id} }
)
tool V3::Tools::DeleteMemory.new
```

**`consolidate!` flow:** same as V3's (build context → instantiate inner agent → invoke → return).

**Context build** (`build_context` private method):

```ruby
window_message_ids = @chat.messages
                          .where(role: "user")
                          .order(:id)
                          .offset(boundary_user_count - 15)
                          .limit(15)
                          .pluck(:id)

touched = Memory.where(last_updated_by_message_id: window_message_ids)
               .or(Memory.where(created_by_message_id: window_message_ids))

store = V3::MemoryStore.new
{
  window_transcript:       render_window(window_message_ids),
  touched_memories_full:   store.render_subset_for_prompt(touched),
  untouched_memory_index:  store.render_index_for_prompt(exclude_ids: touched.pluck(:id))
}
```

`render_window(window_message_ids)` is a private helper on `V4::ConsolidationAgent` that mirrors V3's equivalent — it loads the 15 user messages + their assistant replies in order and formats them for the prompt's "conversation transcript" section. Implementation is copied from `V3::ConsolidationAgent` unchanged.

Positional slicing (not `last(15)`) pins the window to the boundary even if new messages arrive between enqueue and run — same invariant as V3 §6.5.

**Prompt template** at `app/agents/v4/consolidation_agent.prompt.md`. Copy of V3's template. The "Conversation transcript" section (interpolating `%{window_transcript}`) and all writing/output sections are copied unchanged. The single V3 "current memory state" block is split into two new blocks:

```markdown
## Current memory state — touched in this window (full bodies)

These memories were created or updated during the last 15 user messages.
Their full bodies are shown because they are the primary subjects of this
consolidation pass.

%{touched_memories_full}

## Current memory state — everything else (index only)

Every other memory in the store. You see slugs and descriptions only. Use
the `load_memory` tool to fetch any body you need before merging, deleting,
or writing over an existing slug.

%{untouched_memory_index}

## Reading memories

You have three inputs:
- The 15-message conversation window (above).
- Full bodies of memories touched in that window.
- A lean index of every OTHER memory.

Before saving a new memory or renaming an existing one, scan the untouched
index for slugs or descriptions that sound similar. Load any that look
related via `load_memory(type, slug)` and check for overlap. Consolidation
quality depends on not creating a near-duplicate of a memory that already
exists outside the window.
```

Other sections ("Writing memories", "Your task", summary/output format) are copied from V3 unchanged. Does not use `chat_model` — consolidation does not persist its exchange to `chats` / `messages`.

### 5.5 `V4::ConsolidateMemoriesJob` (`app/jobs/v4/consolidate_memories_job.rb`)

Signature: `perform(chat_id:, boundary_user_count:)`.

Near-copy of `V3::ConsolidateMemoriesJob`. Differences:

- Instantiates `V4::ConsolidationAgent` (not V3).
- Turbo broadcasts target the V4 chat thread (`v4_chat_path(@chat)` helpers; chip and memories-panel stream targets are the same DOM ids since the same layout is used).
- Otherwise identical: idempotency on `(chat_id, user_message_count)`, error handling with `discard_on RubyLLM::Error`, aggregation of `saves_count`/`updates_count`/`deletes_count`, `ConsolidationEvent.create!`.

### 5.6 `V4::ChatsController` (`app/controllers/v4/chats_controller.rb`)

Near-copy of `V3::ChatsController`. Scopes to `Chat.where(version: "v4")`. `#create` sets `version: "v4"` on the new chat. `#show` builds the merged message + consolidation-event timeline identically to V3.

### 5.7 `V4::MessagesController` (`app/controllers/v4/messages_controller.rb`)

Near-copy of `V3::MessagesController`. Differences:

- Dispatches to `V4::ChatAgent.find(@chat.id).ask(content)`.
- On 15-user-message boundary, enqueues `V4::ConsolidateMemoriesJob`:

  ```ruby
  user_count = @chat.messages.where(role: "user").count
  if user_count.positive? && (user_count % 15).zero?
    V4::ConsolidateMemoriesJob.perform_later(chat_id: @chat.id, boundary_user_count: user_count)
  end
  ```

- Renders Turbo Stream response with V4-layout route helpers.

### 5.8 Views

Under `app/views/v4/chats/`:

- `index.html.erb` — chat list + "new chat" form, routes to `v4_chats_path`. Copy of V3's index with route helpers swapped.
- `show.html.erb` — thread + memories panel iframe/turbo-frame. Same merged-timeline dispatch as V3: `Message` → `v4/chats/_message`, `ConsolidationEvent` → `v3/chats/_consolidation_chip` (reused directly).
- `_message.html.erb` — copy of V3's with no content changes (still just renders user vs assistant bubble).
- `_consolidation_chip.html.erb` — **not created**. V4 renders `v3/chats/_consolidation_chip` directly.

No V4 memories views — the panel at `/v3/memories` is reused.

## 6. Routes

Add to `config/routes.rb` after the V3 block:

```ruby
namespace :v4 do
  resources :chats, only: %i[index show create destroy] do
    resources :messages, only: %i[create]
  end
end
```

Root still redirects to `/v1/chats`. V4 is opt-in by navigating to `/v4/chats`. No V4 memories routes — the V4 chat show page links to `/v3/memories` for the panel.

## 7. Data flow

### 7.1 Normal chat turn (no `load_memory` call)

1. `POST /v4/chats/:id/messages` → `V4::MessagesController#create`.
2. Controller loads `@chat` (scoped `version: "v4"`), calls `V4::ChatAgent.find(@chat.id).ask(content)`.
3. Agent builds system prompt; `%{memory_index}` interpolated via `V3::MemoryStore.new.render_index_for_prompt`.
4. One LLM request; model replies directly without tool calls.
5. Assistant message persisted via `chat_model`.
6. Controller checks `user_count % 15 == 0`; if so, enqueues `V4::ConsolidateMemoriesJob`.
7. Controller renders Turbo Stream appending user + assistant messages.

**Token cost:** index only (~20–40 tokens per memory). No bodies.

### 7.2 Chat turn with memory lookup

1–3. Same as 7.1.
4. Model emits tool call `load_memory(type: "feedback", slug: "no_mocks_in_integration")`.
5. RubyLLM's tool loop invokes `V4::Tools::LoadMemory#execute`. Returns `{ok: true, body: "..."}` or `{ok: false, error: "not_found" | "invalid type"}`.
6. Model receives tool result; second LLM request with body in history; generates final reply.
7–8. Same as 7.1 steps 5–7.

**Latency cost:** one extra round-trip only when the agent decides to load. Multiple `load_memory` calls within the same assistant turn are parallelized by RubyLLM — N memories in one round-trip.

**Rebuild between turns:** next turn's system prompt is built fresh. Previous-turn tool calls + results remain in conversation history, so recently-loaded bodies persist implicitly without re-fetching. Fresh rebuild ensures newly saved/updated memories appear in the next turn's index.

### 7.3 Consolidation run

1. `V4::ConsolidateMemoriesJob#perform(chat_id:, boundary_user_count:)` fires via Solid Queue.
2. Idempotency check on `ConsolidationEvent.find_by(chat_id:, user_message_count: boundary_user_count)` — return if exists with no error; delete if exists with error (retry path).
3. Resolve boundary message: `chat.messages.where(role: "user").order(:id).offset(boundary_user_count - 1).first`.
4. Build context (§5.4): window message ids, touched memories, untouched index.
5. Instantiate `V4::ConsolidationAgent` with tools wired to boundary provenance + `LoadMemory`.
6. Run the inner agent (one LLM round-trip + tool-call loop). Agent may interleave `load_memory`, `save_memory`, `delete_memory`.
7. Aggregate counts; assemble `summary_operations` JSON.
8. `ConsolidationEvent.create!(chat_id:, user_message_count: boundary_user_count, saves_count:, updates_count:, deletes_count:, summary_operations:)`.
9. Two Turbo broadcasts: append V3 chip partial to `#messages` on V4 chat thread; replace `#memories-panel`.
10. On `RubyLLM::Error`: create `ConsolidationEvent` with `error:` populated, broadcast warning chip. `discard_on RubyLLM::Error` as defense in depth.

**Token cost:** touched bodies (usually 0–5 entries) + index of the rest. Plus any bodies the agent pulls on demand.

## 8. Error handling

### 8.1 `load_memory` for missing slug

Returns `{ok: false, error: "not_found"}`. Agent can recover by re-scanning the index, apologizing, or answering without the body. No raise at the tool layer. Covers the race where a consolidation run deleted the row between index render and tool fire.

### 8.2 `load_memory` with invalid type

Returns `{ok: false, error: "invalid type; must be one of: user, feedback, project, reference"}`. Same shape as V3's save_memory length rejection — the agent sees a structured error and can retry with corrected args.

### 8.3 Prompt-compliance risk (agent skips `load_memory`)

The agent could answer from the description alone, skipping the explicit instruction to load. Not an error condition; addressed by:
- Explicit prompt directive in §5.3 ("Do not answer from the description alone").
- Testable as prompt behavior in `test/agents/v4/chat_agent_test.rb` with scripted turns.
- If production shows repeated skipping, tighten the prompt or add a reasoning-phase validation.

### 8.4 Stale index

The index is a point-in-time snapshot built at prompt-construction time. A concurrent consolidation run can update or delete rows between render and the agent's `load_memory` call. Handled by §8.1 (`not_found`) and the §5.3 prompt directive — eventual consistency is acceptable for a single-user workflow.

### 8.5 Concurrent writes to same slug

Unchanged from V3 §9.1. Unique index on `(type_tag, slug)` + transaction + `RecordNotUnique` retry in `V3::MemoryStore#upsert`.

### 8.6 Provenance cascades on chat/message delete

Unchanged from V3 §9.2. `dependent: :nullify` on reverse associations; memory rows survive deletions with FKs set to null.

### 8.7 Consolidation agent LLM failure

Unchanged from V3 §9.4. `discard_on RubyLLM::Error`; error event with `error:` populated; warning chip broadcast.

### 8.8 Tool failures during consolidation

Structured errors (`{ok: false, error: ...}`) from `load_memory`, `save_memory`, or `delete_memory` are returned to the agent and do not raise. Job counts only successful operations; errored tool calls are ignored in aggregate counts.

### 8.9 Inline save failure

Unchanged from V3 §9.6. Structured errors; agent may retry or surface.

### 8.10 Job enqueue race with controller response

Unchanged from V3 §9.7. `perform_later` is enqueue-then-return; Turbo stream subscription via `turbo_stream_from` in the show view receives broadcasts regardless of ordering.

### 8.11 Chat deleted while job pending

Unchanged from V3 §9.8. `Chat.find_by(id:)` nil check; `consolidation_events` cascade-destroys with the chat; memories survive with FKs nullified.

### 8.12 Missing Gemini key

Unchanged from V3 §9.9. Boot-time + controller-boundary check.

## 9. Testing

Same framework and shape as V1/V2/V3 (Minitest + Capybara). `RubyLLMStub.script(V4::ChatAgent) { ... }` and `RubyLLMStub.script(V4::ConsolidationAgent) { ... }` coexist with V1/V2/V3 scripts; scripted turns are per-agent-class with no interference.

### 9.1 Unit

- `test/tools/v4/load_memory_test.rb`
  - Happy path: existing `(type, slug)` returns `{ok: true, body:}`.
  - Missing slug returns `{ok: false, error: "not_found"}`.
  - Invalid type returns `{ok: false, error: "invalid type..."}` with allowed set.
  - Return shape contains **only** `ok` + `body` (or `error`); no description, provenance, or timestamps.
  - Tool call is recorded in `tool_calls` table.

- `test/services/v3/memory_store_test.rb` (extend; do not duplicate)
  - `render_index_for_prompt` groups by type; entries alphabetized within type; each line is `slug — description (updated Xy ago)`; recency formatter covers minutes/hours/days/"just now".
  - `render_index_for_prompt(exclude_ids:)` omits specified rows.
  - `render_subset_for_prompt(subset)` renders full bodies for an AR relation in the same format as `render_for_prompt`.
  - Existing `render_for_prompt`, `list`, `find`, `upsert`, `delete`, `load_all` tests stay green.

- `test/agents/v4/chat_agent_test.rb`
  - Tools list includes `V4::Tools::LoadMemory`, `V3::Tools::SaveMemory`, `V3::Tools::DeleteMemory`.
  - System prompt interpolates the lean index (assert no full bodies present).
  - Scripted turn: agent calls `load_memory` for a known slug before answering; assert tool-call row + final reply uses the body.
  - Scripted turn: agent answers without loading (index-only prompt renders correctly, no tool calls).
  - `SaveMemory` tool wired with a provenance lambda that resolves to the latest user message at execute time.

- `test/agents/v4/consolidation_agent_test.rb`
  - Tools list identical to chat agent's but with boundary provenance lambda.
  - System prompt contains both `%{touched_memories_full}` (full bodies) and `%{untouched_memory_index}` (index only); no overlap between the two sets.
  - Scripted turn: a near-duplicate slug exists in the untouched index; agent calls `load_memory` for it before issuing `save_memory` (the prompt-compliance check from the §5.4 directive).
  - Error paths.

### 9.2 Job test

- `test/jobs/v4/consolidate_memories_job_test.rb`
  - Idempotency on `(chat_id, boundary_user_count)` (no-op on second run with no error; retry deletes errored event then re-runs).
  - Provenance lambda resolves to the boundary message id during the job.
  - Happy path: counts persisted correctly; `summary_operations` JSON well-formed; Turbo broadcasts fire.
  - Error path: `RubyLLM::Error` caught; `ConsolidationEvent` row with `error:` populated; warning chip broadcast.

### 9.3 Controller tests

- `test/controllers/v4/chats_controller_test.rb`
  - Index scopes to `version: "v4"` (V1/V2/V3 chats not visible).
  - `#create` sets `version: "v4"`.
  - `#show` renders merged message + consolidation-event timeline.
  - `#destroy` cascades `consolidation_events` but leaves memories with nullified FKs.

- `test/controllers/v4/messages_controller_test.rb`
  - `#create` dispatches to `V4::ChatAgent`.
  - On 15th user message, asserts `V4::ConsolidateMemoriesJob` enqueued with correct args; on 16th, nothing enqueues; on 30th, fires again.
  - Turbo Stream response renders correctly.

### 9.4 System

- `test/system/v4/chat_flow_test.rb` — one golden path:
  1. Visit `/v4/chats`, create a new chat.
  2. Send 14 user messages with stubbed assistant replies; agent's prompt is index-only; no `load_memory` calls.
  3. Send one message where the agent is scripted to call `load_memory("user", "joao_role")`; assert `tool_calls` row for `load_memory` with correct args; assistant reply contains the loaded body content.
  4. The 15th user message triggers `V4::ConsolidateMemoriesJob`.
  5. Scripted consolidation agent produces a known set of tool calls.
  6. Assert chip appears with correct counts; memories panel reflects the new state; provenance caption renders with link back to this chat.

**Verification command:** `bin/rails test && bin/rails test:system`.

## 10. Configuration

- **No new credentials.** Reuses V1's Gemini key.
- **No new initializers.**
- **No filesystem roots.** V4 reads and writes through `Memory` AR model via `V3::MemoryStore`.
- **Solid Queue:** `default` queue.
- **Routes:** one new `namespace :v4` block (chats + messages only).
- **`chats.version` values after V4 ships:** `"v1"`, `"v2"`, `"v3"`, `"v4"`.

## 11. Open items / deferred to V5+

- **Embeddings + semantic search.** The natural unlock once bodies are out of the prompt — a `search_memories(query)` tool finding relevant slugs by vector similarity instead of eye-scanning the index.
- **Keyword / FTS search.** Cheaper than embeddings; SQLite `LIKE` or FTS5 over `memories.body`. Same slot as above.
- **Index caps and recency filtering.** Only meaningful once search exists.
- **`load_memories` batch tool.** Rejected in V4 design discussion; parallel single-fetch is sufficient. Revisit if tool-call chattiness becomes a real problem.
- **Per-chat memory scoping.** Carried over from V3 §12.
- **Multi-user support / user-scoped namespaces.** Carried over.
- **JSON API / auth.** Carried over.
- **Optimistic locking between UI deletes and in-flight consolidation runs.** Carried over from V3 §9.3.
- **Stale-index invalidation via Turbo-stream-driven prompt rebuilds.** V4's per-turn fresh rebuild is sufficient for single-user; multi-user will need a tighter invalidation story.
- **Auto-inject bodies of memories the current chat has already loaded.** Marginal win given RubyLLM keeps prior tool-call results in history. Revisit if profiling shows meaningful re-fetching.

## 12. Glossary

- **Lean index** — the per-turn list of `(type, slug, description, recency)` that replaces V3's full-bodies memory section in the chat agent's system prompt. Rendered by `V3::MemoryStore#render_index_for_prompt`.
- **On-demand fetch** — a `load_memory(type, slug)` tool call the agent uses to read a specific memory's body. Returns the body only (no description, no provenance).
- **Touched memories** — memories created or last-updated inside the 15-message consolidation window (same definition as V3 §6.5). In V4's consolidation prompt, these get full bodies inline.
- **Untouched index** — the portion of the lean index shown to the consolidation agent, excluding the touched memories (which appear above it as full bodies).
- **Minimal-parallel** — the V4 shipping pattern: a new `V4::` namespace for the agent layer + chat controllers, but reuses V3's memory store, data model, tools (save/delete), memories controller, views, and consolidation infrastructure. Distinct from V1→V2→V3's full-namespace duplication.
- **Provenance** — carried over from V3. The `created_by_*` and `last_updated_by_*` FK columns on a memory row.
- **Boundary message** — carried over from V3. The Nth user message where N is a positive multiple of 15; its id gets stamped as `*_by_message_id` for consolidation writes.
