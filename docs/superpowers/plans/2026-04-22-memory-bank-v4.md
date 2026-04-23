# Memory Bank V4 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship V4 — the chat agent starts with a **lean index** of memories (type, slug, description, recency) instead of full bodies, and fetches bodies on demand via a new `load_memory(type, slug)` tool. The consolidation agent keeps full bodies for memories touched in the 15-message window but only an index of the rest; it can also call `load_memory`. V4 is additive and minimal-parallel: new `V4::` agent layer + two chat-facing controllers, reusing V3's schema, `Memory` model, `V3::MemoryStore`, `V3::Tools::SaveMemory` / `V3::Tools::DeleteMemory`, memories controller/views, and the consolidation chip partial.

**Architecture:** One new tool class (`V4::Tools::LoadMemory`), two new agents (`V4::ChatAgent`, `V4::ConsolidationAgent`), one new job (`V4::ConsolidateMemoriesJob`), and two new controllers (`V4::ChatsController`, `V4::MessagesController`). `V3::MemoryStore` gains two methods: `render_index_for_prompt(exclude_ids:)` and `render_subset_for_prompt(subset)`. New chats created via `/v4/chats` are tagged `version: "v4"` in the existing `chats.version` column.

**Tech Stack:** Ruby 4.0.1, Rails 8.1.3, SQLite + Solid Queue, RubyLLM 1.14.1, Gemini 2.5 Flash, Hotwire (Turbo + Stimulus), Propshaft, Minitest.

**Spec:** `docs/superpowers/specs/2026-04-22-memory-bank-v4-design.md`

**Prerequisites:**
- V3 must be fully implemented and committed (per `docs/superpowers/plans/2026-04-22-memory-bank-v3.md`). V4 depends on these V3 artifacts existing on disk:
  - `app/services/v3/memory_store.rb` with all current methods.
  - `app/models/memory.rb` with `Memory::TYPES = %w[user feedback project reference].freeze` and the provenance associations.
  - `app/tools/v3/tools/save_memory.rb`, `app/tools/v3/tools/delete_memory.rb`.
  - `app/controllers/v3/memories_controller.rb` + views under `app/views/v3/memories/`.
  - `app/views/v3/chats/_consolidation_chip.html.erb`.
  - `app/agents/v3/chat_agent.prompt.md` (V4's prompt templates are adapted from this).
  - `app/jobs/v3/consolidate_memories_job.rb` (V4's job is a near-copy).
  - V3 routes under `namespace :v3` in `config/routes.rb`.
- `ConsolidationEvent` model and `consolidation_events` table (already present from V2).

**Implementation guidance:**
- Tests first. Every task that adds behavior has a failing test before implementation.
- Commit at the end of every task. Keep commits small and self-describing.
- Gemini is never called in tests — extend the `RubyLLMStub` per-agent-class in the relevant agent test files (same pattern as V2/V3).
- Do not modify anything under `app/.../v1/`, `app/.../v2/`, `app/.../v3/` (except the two additive methods on `V3::MemoryStore` called out in Tasks 1 and 2), `test/.../v1/`, `test/.../v2/`, `test/.../v3/`, or the V1/V2/V3 route blocks in `config/routes.rb`. V1, V2, and V3 are frozen.
- V4 views are copies of V3's with route helpers swapped (`v3_chat_path` → `v4_chat_path`). The consolidation chip partial at `app/views/v3/chats/_consolidation_chip.html.erb` is rendered directly from V4's show page — no V4 copy.

---

## Task 1: `V3::MemoryStore#render_index_for_prompt`

Add a new public method to `V3::MemoryStore` that renders a compact grouped-by-type listing (slug, description, recency) for any subset-excluded set of memories. Used by V4's chat agent and (for the untouched subset) the V4 consolidation agent.

**Files:**
- Modify: `app/services/v3/memory_store.rb`
- Modify: `test/services/v3/memory_store_test.rb`

- [ ] **Step 1: Write the failing tests**

Append the following tests to `test/services/v3/memory_store_test.rb` (inside the existing `MemoryStoreTest` class, after the existing `render_for_prompt` tests):

```ruby
test "render_index_for_prompt groups by type with header" do
  store = V3::MemoryStore.new
  store.upsert(:user,    "role",    description: "Senior dev",   body: "body1", provenance: nil)
  store.upsert(:project, "roadmap", description: "Q2 roadmap",   body: "body2", provenance: nil)

  output = store.render_index_for_prompt

  assert_includes output, "## user"
  assert_includes output, "## feedback"
  assert_includes output, "## project"
  assert_includes output, "## reference"
  # user header appears before the user entry
  assert output.index("## user") < output.index("role")
end

test "render_index_for_prompt renders one line per memory as 'slug — description (updated ...)'" do
  store = V3::MemoryStore.new
  store.upsert(:user, "role", description: "Senior dev", body: "body", provenance: nil)

  output = store.render_index_for_prompt

  assert_match(/- role — Senior dev \(updated .+\)/, output)
end

test "render_index_for_prompt alphabetizes entries within a type" do
  store = V3::MemoryStore.new
  store.upsert(:user, "zebra", description: "z", body: "b", provenance: nil)
  store.upsert(:user, "alpha", description: "a", body: "b", provenance: nil)
  store.upsert(:user, "mango", description: "m", body: "b", provenance: nil)

  output = store.render_index_for_prompt
  user_section = output.split("## user")[1].to_s.split("## ")[0]
  positions = %w[alpha mango zebra].map { |slug| user_section.index(slug) }

  assert positions.each_cons(2).all? { |a, b| a < b }, "expected alphabetical order, got: #{positions.inspect}"
end

test "render_index_for_prompt does NOT include memory bodies" do
  store = V3::MemoryStore.new
  store.upsert(:user, "role", description: "Senior dev", body: "SECRET_BODY_CONTENT", provenance: nil)

  output = store.render_index_for_prompt

  refute_includes output, "SECRET_BODY_CONTENT"
end

test "render_index_for_prompt renders empty type sections with (none)" do
  output = V3::MemoryStore.new.render_index_for_prompt
  assert_includes output, "## user"
  assert_match(/## user\s*\n\s*_\(none\)_/, output)
end

test "render_index_for_prompt exclude_ids omits specified rows" do
  store = V3::MemoryStore.new
  result_a = store.upsert(:user, "keep",    description: "k", body: "b", provenance: nil)
  result_b = store.upsert(:user, "exclude", description: "e", body: "b", provenance: nil)

  output = store.render_index_for_prompt(exclude_ids: [result_b[:memory].id])

  assert_includes output, "keep"
  refute_includes output, "exclude"
end

test "render_index_for_prompt recency formatter covers minutes, hours, days, just now" do
  store = V3::MemoryStore.new
  result = store.upsert(:user, "fresh", description: "f", body: "b", provenance: nil)

  # Just now (within a minute)
  assert_match(/just now/, store.render_index_for_prompt)

  # Backdate 5 minutes
  result[:memory].update_column(:updated_at, 5.minutes.ago)
  assert_match(/5m ago/, store.render_index_for_prompt)

  # Backdate 3 hours
  result[:memory].update_column(:updated_at, 3.hours.ago)
  assert_match(/3h ago/, store.render_index_for_prompt)

  # Backdate 2 days
  result[:memory].update_column(:updated_at, 2.days.ago)
  assert_match(/2d ago/, store.render_index_for_prompt)
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/services/v3/memory_store_test.rb`
Expected: multiple FAILs / ERRORs ("undefined method `render_index_for_prompt` for V3::MemoryStore").

- [ ] **Step 3: Implement `render_index_for_prompt`**

Edit `app/services/v3/memory_store.rb`. Inside the `V3::MemoryStore` class, add the following public method directly below the existing `render_for_prompt` method:

```ruby
def render_index_for_prompt(exclude_ids: [])
  exclude_set = Array(exclude_ids).to_set
  lines = []
  Memory::TYPES.each do |type|
    lines << "## #{type}"
    entries = list(type).reject { |m| exclude_set.include?(m.id) }
    if entries.empty?
      lines << "_(none)_"
    else
      entries.each do |m|
        lines << "- #{m.slug} — #{m.description} (updated #{format_recency(m.updated_at)})"
      end
    end
    lines << ""
  end
  lines.join("\n").rstrip + "\n"
end
```

In the `private` section (at the bottom of the class, after `stamp_provenance`), add:

```ruby
def format_recency(timestamp)
  seconds = (Time.current - timestamp).to_i
  return "just now" if seconds < 60

  minutes = seconds / 60
  return "#{minutes}m ago" if minutes < 60

  hours = minutes / 60
  return "#{hours}h ago" if hours < 24

  days = hours / 24
  "#{days}d ago"
end
```

Also ensure `require "set"` is present at the top of the file (if not already). If the file does not yet require `set`, prepend this line before `module V3`:

```ruby
require "set"
```

- [ ] **Step 4: Run tests and confirm pass**

Run: `bin/rails test test/services/v3/memory_store_test.rb`
Expected: all tests green.

- [ ] **Step 5: Commit**

```bash
git add app/services/v3/memory_store.rb test/services/v3/memory_store_test.rb
git commit -m "feat(v4): V3::MemoryStore#render_index_for_prompt"
```

---

## Task 2: `V3::MemoryStore#render_subset_for_prompt`

Add a companion method that renders full bodies for a given `ActiveRecord::Relation<Memory>` or `Array<Memory>` subset. Used by V4's consolidation agent for the "touched in this window" block.

**Files:**
- Modify: `app/services/v3/memory_store.rb`
- Modify: `test/services/v3/memory_store_test.rb`

- [ ] **Step 1: Write the failing tests**

Append to `test/services/v3/memory_store_test.rb`:

```ruby
test "render_subset_for_prompt renders full bodies for given subset, grouped by type" do
  store = V3::MemoryStore.new
  store.upsert(:user,    "role",    description: "Senior dev", body: "USER_BODY",    provenance: nil)
  store.upsert(:project, "roadmap", description: "Q2",         body: "PROJECT_BODY", provenance: nil)
  store.upsert(:feedback, "never", description: "nope",         body: "EXCLUDED",     provenance: nil)

  subset = Memory.where(type_tag: %w[user project])
  output = store.render_subset_for_prompt(subset)

  assert_includes output, "USER_BODY"
  assert_includes output, "PROJECT_BODY"
  refute_includes output, "EXCLUDED"
  assert_includes output, "## user"
  assert_includes output, "## project"
end

test "render_subset_for_prompt accepts an Array of Memory records" do
  store = V3::MemoryStore.new
  result = store.upsert(:user, "role", description: "d", body: "ARRAY_BODY", provenance: nil)

  output = store.render_subset_for_prompt([result[:memory]])

  assert_includes output, "ARRAY_BODY"
end

test "render_subset_for_prompt returns sensible output for empty subset" do
  output = V3::MemoryStore.new.render_subset_for_prompt([])
  assert_kind_of String, output
  refute_includes output, "SECRET"
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/services/v3/memory_store_test.rb -n /render_subset_for_prompt/`
Expected: FAILs ("undefined method `render_subset_for_prompt`").

- [ ] **Step 3: Implement `render_subset_for_prompt`**

Edit `app/services/v3/memory_store.rb`. Add the following public method directly below `render_index_for_prompt`:

```ruby
def render_subset_for_prompt(subset)
  grouped = Array(subset).group_by { |m| m.type_tag }

  lines = []
  Memory::TYPES.each do |type|
    entries = (grouped[type] || []).sort_by(&:slug)
    next if entries.empty?

    lines << "## #{type}"
    entries.each do |e|
      lines << "### #{e.slug}"
      lines << "_#{e.description}_"
      lines << ""
      lines << e.body.to_s.strip
      lines << ""
    end
    lines << ""
  end
  lines.join("\n").rstrip + "\n"
end
```

- [ ] **Step 4: Run tests and confirm pass**

Run: `bin/rails test test/services/v3/memory_store_test.rb`
Expected: all tests green (including the new `render_subset_for_prompt` tests and the earlier `render_index_for_prompt` tests).

- [ ] **Step 5: Commit**

```bash
git add app/services/v3/memory_store.rb test/services/v3/memory_store_test.rb
git commit -m "feat(v4): V3::MemoryStore#render_subset_for_prompt"
```

---

## Task 3: `V4::Tools::LoadMemory`

New read-only `RubyLLM::Tool`. Returns `{ok: true, body: "..."}` or `{ok: false, error: "not_found" | "invalid type"}`. No provenance lambda (reads don't write).

**Files:**
- Create: `app/tools/v4/tools/load_memory.rb`
- Create: `test/tools/v4/load_memory_test.rb`

- [ ] **Step 1: Write the failing test**

Create `test/tools/v4/load_memory_test.rb`:

```ruby
require "test_helper"

class V4::Tools::LoadMemoryTest < ActiveSupport::TestCase
  setup do
    @store = V3::MemoryStore.new
    @tool  = V4::Tools::LoadMemory.new
  end

  test "returns body when (type, slug) matches an existing memory" do
    @store.upsert(:user, "role", description: "d", body: "Senior developer", provenance: nil)

    result = @tool.execute(type: "user", slug: "role")

    assert_equal true, result[:ok]
    assert_equal "Senior developer", result[:body]
  end

  test "returns {ok: false, error: 'not_found'} when slug does not exist" do
    result = @tool.execute(type: "user", slug: "nonexistent")

    assert_equal false, result[:ok]
    assert_equal "not_found", result[:error]
  end

  test "returns {ok: false, error: 'invalid type...'} when type is not in Memory::TYPES" do
    result = @tool.execute(type: "preference", slug: "whatever")

    assert_equal false, result[:ok]
    assert_match(/invalid type/, result[:error])
    assert_match(/user/, result[:error])
    assert_match(/feedback/, result[:error])
    assert_match(/project/, result[:error])
    assert_match(/reference/, result[:error])
  end

  test "return shape does NOT include description, provenance, or timestamps" do
    @store.upsert(:user, "role", description: "Senior dev", body: "body", provenance: {chat_id: 1, message_id: 2})
    result = @tool.execute(type: "user", slug: "role")

    refute result.key?(:description), "result should not include description: #{result.inspect}"
    refute result.key?(:created_by_chat_id)
    refute result.key?(:last_updated_by_chat_id)
    refute result.key?(:updated_at)
    refute result.key?(:created_at)
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/tools/v4/load_memory_test.rb`
Expected: FAIL ("uninitialized constant V4").

- [ ] **Step 3: Create `V4::Tools::LoadMemory`**

Create `app/tools/v4/tools/load_memory.rb`:

```ruby
module V4
  module Tools
    class LoadMemory < RubyLLM::Tool
      description <<~DESC
        Load the full body of a memory by its type and slug. Use when the
        index shows a memory that might be relevant to the current user turn
        and you need to read its contents before answering. Do not answer
        from the description line alone — descriptions are summaries, not
        sources. Returns {ok: true, body: "..."} on success, or
        {ok: false, error: "not_found"} if no memory with that type/slug
        exists.
      DESC

      param :type, type: :string, desc: "One of: user, feedback, project, reference"
      param :slug, type: :string, desc: "Memory slug within the type"

      def execute(type:, slug:)
        unless Memory::TYPES.include?(type.to_s)
          return {
            ok: false,
            error: "invalid type; must be one of: #{Memory::TYPES.join(', ')}"
          }
        end

        memory = Memory.find_by(type_tag: type.to_s, slug: slug.to_s)
        return {ok: false, error: "not_found"} unless memory

        {ok: true, body: memory.body}
      rescue => e
        Rails.logger.error("[V4::Tools::LoadMemory] #{e.class}: #{e.message}")
        {ok: false, error: "internal_error: #{e.message}"}
      end
    end
  end
end
```

- [ ] **Step 4: Run tests and confirm pass**

Run: `bin/rails test test/tools/v4/load_memory_test.rb`
Expected: all tests green.

- [ ] **Step 5: Commit**

```bash
git add app/tools/v4/tools/load_memory.rb test/tools/v4/load_memory_test.rb
git commit -m "feat(v4): LoadMemory tool — read body by (type, slug)"
```

---

## Task 4: `V4::ChatAgent` + prompt template

New agent: inherits `RubyLLM::Agent`, uses the lean index instead of full bodies, tools list = `LoadMemory` + reused V3 `SaveMemory` / `DeleteMemory`.

**Files:**
- Create: `app/agents/v4/chat_agent.rb`
- Create: `app/agents/v4/chat_agent.prompt.md`
- Create: `test/agents/v4/chat_agent_test.rb`

- [ ] **Step 1: Create the prompt template**

Create `app/agents/v4/chat_agent.prompt.md`:

```markdown
You are the V4 Memory Bank chat agent.

Today is %{current_date}.

## Your memory — index only

You have persistent memory across conversations. Below is a lean index of
every memory: type, slug, short description, and recency. Bodies are NOT
included here — you must fetch them on demand.

%{memory_index}

## Reading memories

When a user turn touches on something you think a memory covers:

1. Find the (type, slug) in the index above.
2. Call `load_memory(type: "...", slug: "...")` to read the body.
3. Use the body in your reply.

Do not answer from the description alone — descriptions are summaries, not
sources. If the index shows a memory that could be relevant, load it before
answering. If nothing in the index looks relevant, say so.

## Writing memories

When the user reveals a durable fact, save it with `save_memory`. Use one
of these four types:

- **user**: stable attributes of the user — role, tools, strengths, goals.
- **feedback**: how the user wants us to work — style rules, critique norms.
- **project**: durable facts about an ongoing project or codebase.
- **reference**: pointers to external docs / links / resources.

Keep each memory focused on ONE clear fact. Body must be <= 500 characters;
the tool will reject anything longer.

Use `delete_memory(type, slug)` to remove an entry that is clearly wrong or
superseded.

## Consolidation

Every 15 user messages a background consolidation pass reviews the memory
store, merges duplicates, and tightens wording. You'll see a chip in the
thread when a pass completes. Don't try to consolidate yourself inline —
the periodic pass is the right tool for that.
```

- [ ] **Step 2: Write the failing agent test**

Create `test/agents/v4/chat_agent_test.rb`:

```ruby
require "test_helper"

class V4::ChatAgentTest < ActiveSupport::TestCase
  test "tools list includes LoadMemory plus V3 SaveMemory and DeleteMemory" do
    tools_proc = V4::ChatAgent.tools
    tools_array = tools_proc.is_a?(Proc) ? tools_proc.call : Array(tools_proc)
    tool_classes = tools_array.map(&:class)

    assert_includes tool_classes, V4::Tools::LoadMemory
    assert_includes tool_classes, V3::Tools::SaveMemory
    assert_includes tool_classes, V3::Tools::DeleteMemory
  end

  test "system prompt interpolates the lean index, not full bodies" do
    V3::MemoryStore.new.upsert(
      :user, "role",
      description: "Senior developer",
      body:        "FULL_BODY_CONTENT_SHOULD_NOT_APPEAR",
      provenance:  nil
    )

    instructions_proc = V4::ChatAgent.instructions
    rendered = instructions_proc.is_a?(Proc) ? instructions_proc.call : instructions_proc.to_s

    assert_includes rendered, "role"
    assert_includes rendered, "Senior developer"
    refute_includes rendered, "FULL_BODY_CONTENT_SHOULD_NOT_APPEAR"
  end

  test "system prompt contains the 'Reading memories' guidance" do
    instructions_proc = V4::ChatAgent.instructions
    rendered = instructions_proc.is_a?(Proc) ? instructions_proc.call : instructions_proc.to_s

    assert_includes rendered, "Reading memories"
    assert_includes rendered, "load_memory"
    assert_includes rendered, "Do not answer from the description alone"
  end
end
```

- [ ] **Step 3: Run and confirm failure**

Run: `bin/rails test test/agents/v4/chat_agent_test.rb`
Expected: FAIL ("uninitialized constant V4::ChatAgent").

- [ ] **Step 4: Create `V4::ChatAgent`**

Create `app/agents/v4/chat_agent.rb`:

```ruby
module V4
  class ChatAgent < RubyLLM::Agent
    chat_model Chat
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v4/chat_agent.prompt.md")).freeze

    instructions -> {
      format(PROMPT_TEMPLATE,
        current_date: Date.current.iso8601,
        memory_index: V3::MemoryStore.new.render_index_for_prompt
      )
    }

    tools do
      chat_obj = chat
      [
        V4::Tools::LoadMemory.new,
        V3::Tools::SaveMemory.new(
          provenance: -> {
            {
              chat_id:    chat_obj&.id,
              message_id: chat_obj&.messages&.where(role: "user")&.order(:id)&.last&.id
            }
          }
        ),
        V3::Tools::DeleteMemory.new
      ]
    end
  end
end
```

Note: `chat` inside the `tools do` block is the RubyLLM-provided binding to the active chat; we alias it into `chat_obj` so the closure captures the right binding when the lambda fires at execute time. If `chat` is not the correct accessor in the project's RubyLLM version, mirror the pattern used in `app/agents/v3/chat_agent.rb` (which is the authoritative reference for how provenance lambdas are wired in this project).

- [ ] **Step 5: Run tests and confirm pass**

Run: `bin/rails test test/agents/v4/chat_agent_test.rb`
Expected: all tests green.

- [ ] **Step 6: Commit**

```bash
git add app/agents/v4/chat_agent.rb app/agents/v4/chat_agent.prompt.md test/agents/v4/chat_agent_test.rb
git commit -m "feat(v4): ChatAgent with lean index + LoadMemory tool"
```

---

## Task 5: `V4::ConsolidationAgent` + prompt template

Plain Ruby class wrapping an inner `RubyLLM::Agent` (same pattern as `V3::ConsolidationAgent`). Its prompt shows full bodies for memories **touched** in the 15-window + a lean index of everything else. Same three tools as the chat agent.

**Files:**
- Create: `app/agents/v4/consolidation_agent.rb`
- Create: `app/agents/v4/consolidation_agent.prompt.md`
- Create: `test/agents/v4/consolidation_agent_test.rb`

- [ ] **Step 1: Create the prompt template**

Create `app/agents/v4/consolidation_agent.prompt.md`:

```markdown
You are the V4 Memory Bank consolidation agent.

Every 15 user messages you review the recent conversation and the memory
store, then merge duplicates, tighten wording, and delete obsolete entries.

## Boundary

This pass was triggered by user message #%{boundary}.

## Conversation transcript (last 15 user messages + replies)

%{window_transcript}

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

## Writing memories

Use `save_memory(type, slug, description, body)` to create or replace an
entry, and `delete_memory(type, slug)` to remove obsolete ones. Body must
be <= 500 characters.

## Your task

Run the consolidation now. When you're done, stop emitting tool calls and
produce no further output.
```

- [ ] **Step 2: Write the failing agent test**

Create `test/agents/v4/consolidation_agent_test.rb`:

```ruby
require "test_helper"

class V4::ConsolidationAgentTest < ActiveSupport::TestCase
  setup do
    @chat = V4::ChatAgent.create!(version: "v4")
    @store = V3::MemoryStore.new
  end

  test "build_context splits memories into touched (full bodies) and untouched (index only)" do
    # Create a user message that will be part of the window
    user_msg = @chat.messages.create!(role: "user", content: "hello", model_id: nil)

    # Touched memory: last_updated_by_message points at user_msg
    touched = @store.upsert(:user, "touched", description: "T", body: "TOUCHED_BODY",
                            provenance: {chat_id: @chat.id, message_id: user_msg.id})
    # Untouched memory: provenance unrelated
    untouched = @store.upsert(:project, "untouched", description: "U", body: "UNTOUCHED_BODY",
                              provenance: nil)

    context = V4::ConsolidationAgent.build_context(chat: @chat, boundary_user_count: 1)

    assert_includes context[:touched_memories_full],  "TOUCHED_BODY"
    refute_includes context[:touched_memories_full],  "UNTOUCHED_BODY"

    assert_includes context[:untouched_memory_index], "untouched"
    assert_includes context[:untouched_memory_index], "U"
    refute_includes context[:untouched_memory_index], "UNTOUCHED_BODY"
    refute_includes context[:untouched_memory_index], "touched"
  end

  test "tools list includes LoadMemory, SaveMemory, DeleteMemory" do
    tools_proc = V4::ConsolidationAgent.tools
    tools_array = tools_proc.is_a?(Proc) ? tools_proc.call : Array(tools_proc)
    tool_classes = tools_array.map(&:class)

    assert_includes tool_classes, V4::Tools::LoadMemory
    assert_includes tool_classes, V3::Tools::SaveMemory
    assert_includes tool_classes, V3::Tools::DeleteMemory
  end

  test "consolidate! raises gracefully on LLM error (propagates RubyLLM::Error)" do
    # Script the inner agent to raise
    RubyLLMStub.script(V4::ConsolidationAgent) do |turn|
      turn.raises(RubyLLM::Error.new("boom"))
    end

    @chat.messages.create!(role: "user", content: "hi", model_id: nil)

    assert_raises(RubyLLM::Error) do
      V4::ConsolidationAgent.consolidate!(chat: @chat, boundary_user_count: 1)
    end
  end

  test "consolidate! aggregates tool results into counts" do
    RubyLLMStub.script(V4::ConsolidationAgent) do |turn|
      turn.tool_call(:save_memory,   {type: "user",    slug: "newone",  description: "d", body: "b"})
      turn.tool_call(:save_memory,   {type: "user",    slug: "role",    description: "d", body: "updated"})
      turn.tool_call(:delete_memory, {type: "project", slug: "obsolete"})
      turn.text("done")
    end

    # Prepare: 'role' exists (so second save is an update), 'obsolete' exists (so delete succeeds)
    @store.upsert(:user, "role", description: "old", body: "old", provenance: nil)
    @store.upsert(:project, "obsolete", description: "o", body: "o", provenance: nil)
    @chat.messages.create!(role: "user", content: "hi", model_id: nil)

    result = V4::ConsolidationAgent.consolidate!(chat: @chat, boundary_user_count: 1)

    assert_equal 1, result[:saves_count]
    assert_equal 1, result[:updates_count]
    assert_equal 1, result[:deletes_count]
  end
end
```

Note: the `RubyLLMStub.script(V4::ConsolidationAgent)` helper must exist for V4 before this test runs. If the project's `RubyLLMStub` registers per-agent-class scripts dynamically (as with V2 and V3), no change is needed — just call `script` with the V4 class. If it requires explicit registration, mirror the V2/V3 setup by adding an `agent_classes` entry for `V4::ConsolidationAgent` and `V4::ChatAgent` in the stub's initialization.

- [ ] **Step 3: Run and confirm failure**

Run: `bin/rails test test/agents/v4/consolidation_agent_test.rb`
Expected: FAIL ("uninitialized constant V4::ConsolidationAgent").

- [ ] **Step 4: Create `V4::ConsolidationAgent`**

Create `app/agents/v4/consolidation_agent.rb`:

```ruby
module V4
  class ConsolidationAgent < RubyLLM::Agent
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v4/consolidation_agent.prompt.md")).freeze

    # Placeholder tools list for agent-level introspection.
    # consolidate! rebuilds this with a boundary-bound provenance lambda before each run.
    tools do
      [
        V4::Tools::LoadMemory.new,
        V3::Tools::SaveMemory.new(provenance: -> { {chat_id: nil, message_id: nil} }),
        V3::Tools::DeleteMemory.new
      ]
    end

    # Public entry point used by V4::ConsolidateMemoriesJob.
    # Returns a Hash: {saves_count:, updates_count:, deletes_count:, summary_operations:}.
    # Raises RubyLLM::Error on LLM failures; the job catches and records the error.
    def self.consolidate!(chat:, boundary_user_count:)
      context     = build_context(chat: chat, boundary_user_count: boundary_user_count)
      boundary_id = context[:boundary_message_id]

      system_text = format(PROMPT_TEMPLATE,
        boundary:               boundary_user_count,
        window_transcript:      context[:window_transcript],
        touched_memories_full:  context[:touched_memories_full],
        untouched_memory_index: context[:untouched_memory_index]
      )

      # Rebuild tools with boundary provenance binding for this specific run
      run_tools = [
        V4::Tools::LoadMemory.new,
        V3::Tools::SaveMemory.new(
          provenance: -> { {chat_id: chat.id, message_id: boundary_id} }
        ),
        V3::Tools::DeleteMemory.new
      ]

      tool_results = []
      llm_chat = RubyLLM.chat(model: chat_kwargs[:model])
        .with_instructions(system_text)
        .with_tools(*run_tools)
      llm_chat.on_tool_result { |result| tool_results << result }
      llm_chat.ask("Run the consolidation now.")

      aggregate(tool_results)
    end

    def self.build_context(chat:, boundary_user_count:)
      window_message_ids = chat.messages
                                .where(role: "user")
                                .order(:id)
                                .offset([boundary_user_count - 15, 0].max)
                                .limit(15)
                                .pluck(:id)

      boundary_message_id = chat.messages
                                 .where(role: "user")
                                 .order(:id)
                                 .offset(boundary_user_count - 1)
                                 .limit(1)
                                 .pluck(:id)
                                 .first

      touched = Memory.where(last_updated_by_message_id: window_message_ids)
                     .or(Memory.where(created_by_message_id: window_message_ids))

      store = V3::MemoryStore.new

      {
        boundary_message_id:     boundary_message_id,
        window_transcript:       render_window(chat, window_message_ids),
        touched_memories_full:   store.render_subset_for_prompt(touched),
        untouched_memory_index:  store.render_index_for_prompt(exclude_ids: touched.pluck(:id))
      }
    end

    def self.render_window(chat, user_message_ids)
      return "(no messages)" if user_message_ids.empty?

      start_id = user_message_ids.first
      chat.messages
          .where("id >= ?", start_id)
          .order(:created_at)
          .reject { |m| m.role == "tool" }
          .map    { |m| "#{m.role}: #{m.content.to_s.strip}" }
          .join("\n\n")
    end

    def self.aggregate(results)
      saves   = results.count { |r| r[:ok] && r[:created] == true }
      updates = results.count { |r| r[:ok] && r[:created] == false && !r[:skipped] && r.key?(:created) }
      deletes = results.count { |r| r[:ok] && !r.key?(:created) && !r.key?(:body) }

      operations = results.select { |r| r[:ok] }.map do |r|
        op = if r.key?(:created)
          r[:skipped] ? nil : (r[:created] ? "save" : "update")
        elsif r.key?(:body)
          nil  # load_memory results are not persisted in summary_operations
        else
          "delete"
        end
        op && {op: op, type: r[:type], slug: r[:slug]}
      end.compact

      {
        saves_count:        saves,
        updates_count:      updates,
        deletes_count:      deletes,
        summary_operations: operations
      }
    end
  end
end
```

- [ ] **Step 5: Run tests and confirm pass**

Run: `bin/rails test test/agents/v4/consolidation_agent_test.rb`
Expected: all tests green.

- [ ] **Step 6: Commit**

```bash
git add app/agents/v4/consolidation_agent.rb app/agents/v4/consolidation_agent.prompt.md test/agents/v4/consolidation_agent_test.rb
git commit -m "feat(v4): ConsolidationAgent with hybrid full-bodies + lean index"
```

---

## Task 6: `V4::ConsolidateMemoriesJob`

Near-copy of `V3::ConsolidateMemoriesJob`. Differences: instantiates `V4::ConsolidationAgent`, broadcasts to V4 chat page using the shared V3 chip partial.

**Files:**
- Create: `app/jobs/v4/consolidate_memories_job.rb`
- Create: `test/jobs/v4/consolidate_memories_job_test.rb`

- [ ] **Step 1: Write the failing job test**

Create `test/jobs/v4/consolidate_memories_job_test.rb`:

```ruby
require "test_helper"

class V4::ConsolidateMemoriesJobTest < ActiveJob::TestCase
  setup do
    @chat = V4::ChatAgent.create!(version: "v4")
    15.times { |i| @chat.messages.create!(role: "user", content: "user #{i}", model_id: nil) }
  end

  test "idempotent: second run with same boundary does nothing if prior event has no error" do
    ConsolidationEvent.create!(
      chat:               @chat,
      user_message_count: 15,
      saves_count:        0,
      updates_count:      0,
      deletes_count:      0,
      summary_operations: []
    )

    assert_no_difference -> { ConsolidationEvent.count } do
      V4::ConsolidateMemoriesJob.perform_now(chat_id: @chat.id, boundary_user_count: 15)
    end
  end

  test "retries when prior event had an error (deletes old event, runs again)" do
    ConsolidationEvent.create!(
      chat:               @chat,
      user_message_count: 15,
      error:              "prior failure"
    )

    RubyLLMStub.script(V4::ConsolidationAgent) do |turn|
      turn.text("ok")
    end

    V4::ConsolidateMemoriesJob.perform_now(chat_id: @chat.id, boundary_user_count: 15)

    events = ConsolidationEvent.where(chat: @chat, user_message_count: 15)
    assert_equal 1, events.count
    assert_nil events.first.error
  end

  test "happy path: creates ConsolidationEvent with counts and broadcasts Turbo streams" do
    V3::MemoryStore.new.upsert(:user, "r", description: "d", body: "old", provenance: nil)

    RubyLLMStub.script(V4::ConsolidationAgent) do |turn|
      turn.tool_call(:save_memory, {type: "user", slug: "r", description: "d", body: "updated"})
      turn.text("done")
    end

    broadcasts = capture_broadcasts("chat_#{@chat.id}") do
      V4::ConsolidateMemoriesJob.perform_now(chat_id: @chat.id, boundary_user_count: 15)
    end

    event = ConsolidationEvent.find_by!(chat: @chat, user_message_count: 15)
    assert_nil event.error
    assert_equal 0, event.saves_count
    assert_equal 1, event.updates_count
    assert_equal 0, event.deletes_count

    assert broadcasts.any?, "expected at least one Turbo broadcast"
  end

  test "error path: persists ConsolidationEvent with error and broadcasts warning chip" do
    RubyLLMStub.script(V4::ConsolidationAgent) do |turn|
      turn.raises(RubyLLM::Error.new("llm_down"))
    end

    V4::ConsolidateMemoriesJob.perform_now(chat_id: @chat.id, boundary_user_count: 15)

    event = ConsolidationEvent.find_by!(chat: @chat, user_message_count: 15)
    assert_match(/llm_down/, event.error.to_s)
  end

  test "returns silently if chat does not exist" do
    @chat.destroy

    assert_nothing_raised do
      V4::ConsolidateMemoriesJob.perform_now(chat_id: @chat.id, boundary_user_count: 15)
    end
  end
end
```

Note: `capture_broadcasts` is provided by `ActionCable::Channel::TestCase` helpers in Rails 8; if not available in the project's `test_helper.rb`, mirror the technique used by `test/jobs/v3/consolidate_memories_job_test.rb` (which the V3 plan establishes).

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/jobs/v4/consolidate_memories_job_test.rb`
Expected: FAIL ("uninitialized constant V4::ConsolidateMemoriesJob").

- [ ] **Step 3: Create `V4::ConsolidateMemoriesJob`**

Create `app/jobs/v4/consolidate_memories_job.rb`:

```ruby
module V4
  class ConsolidateMemoriesJob < ApplicationJob
    queue_as :default
    discard_on RubyLLM::Error

    def perform(chat_id:, boundary_user_count:)
      chat = Chat.find_by(id: chat_id)
      return unless chat

      existing = ConsolidationEvent.find_by(chat_id: chat.id, user_message_count: boundary_user_count)
      return if existing && existing.error.blank?
      existing&.destroy

      begin
        result = V4::ConsolidationAgent.consolidate!(chat: chat, boundary_user_count: boundary_user_count)
        event = ConsolidationEvent.create!(
          chat:               chat,
          user_message_count: boundary_user_count,
          saves_count:        result[:saves_count],
          updates_count:      result[:updates_count],
          deletes_count:      result[:deletes_count],
          summary_operations: result[:summary_operations]
        )

        stream_name = "chat_#{chat.id}"
        Turbo::StreamsChannel.broadcast_append_to(
          stream_name,
          target:  "messages",
          partial: "v3/chats/consolidation_chip",
          locals:  { event: event }
        )
        Turbo::StreamsChannel.broadcast_replace_to(
          stream_name,
          target:  "memories-panel",
          partial: "v3/memories/panel",
          locals:  { memories: V3::MemoryStore.new.load_all }
        )
      rescue RubyLLM::Error => e
        Rails.logger.error("[V4::ConsolidateMemoriesJob] #{e.class}: #{e.message}")
        event = ConsolidationEvent.create!(
          chat:               chat,
          user_message_count: boundary_user_count,
          error:              e.message
        )
        Turbo::StreamsChannel.broadcast_append_to(
          "chat_#{chat.id}",
          target:  "messages",
          partial: "v3/chats/consolidation_chip",
          locals:  { event: event }
        )
      end
    end
  end
end
```

- [ ] **Step 4: Run tests and confirm pass**

Run: `bin/rails test test/jobs/v4/consolidate_memories_job_test.rb`
Expected: all tests green.

- [ ] **Step 5: Commit**

```bash
git add app/jobs/v4/consolidate_memories_job.rb test/jobs/v4/consolidate_memories_job_test.rb
git commit -m "feat(v4): ConsolidateMemoriesJob"
```

---

## Task 7: Add V4 routes

**Files:**
- Modify: `config/routes.rb`

- [ ] **Step 1: Add the V4 namespace block**

Edit `config/routes.rb`. Insert the following block inside `Rails.application.routes.draw do ... end`, immediately after the `namespace :v3 do ... end` block (or after `namespace :v2` if `:v3` doesn't exist yet in this branch — the plan's prerequisites say V3 must be complete, but treat this as defensive):

```ruby
namespace :v4 do
  resources :chats, only: %i[index show create destroy] do
    resources :messages, only: %i[create]
  end
end
```

The full `config/routes.rb` should end up looking like:

```ruby
Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  root to: redirect("/v1/chats")

  namespace :v1 do
    # ...existing V1 routes...
  end

  namespace :v2 do
    # ...existing V2 routes...
  end

  namespace :v3 do
    # ...existing V3 routes...
  end

  namespace :v4 do
    resources :chats, only: %i[index show create destroy] do
      resources :messages, only: %i[create]
    end
  end
end
```

No V4 memories routes — V4 chats link to `/v3/memories`.

- [ ] **Step 2: Verify routes**

Run: `bin/rails routes | grep v4`
Expected output includes:

```
       v4_chats GET    /v4/chats(.:format)                                                     v4/chats#index
                POST   /v4/chats(.:format)                                                     v4/chats#create
        v4_chat GET    /v4/chats/:id(.:format)                                                 v4/chats#show
                DELETE /v4/chats/:id(.:format)                                                 v4/chats#destroy
v4_chat_messages POST   /v4/chats/:chat_id/messages(.:format)                                   v4/chats/messages#create
```

- [ ] **Step 3: Commit**

```bash
git add config/routes.rb
git commit -m "feat(v4): routes"
```

---

## Task 8: `V4::ChatsController`

**Files:**
- Create: `app/controllers/v4/chats_controller.rb`
- Create: `test/controllers/v4/chats_controller_test.rb`

- [ ] **Step 1: Write the failing controller test**

Create `test/controllers/v4/chats_controller_test.rb`:

```ruby
require "test_helper"

class V4::ChatsControllerTest < ActionDispatch::IntegrationTest
  test "index scopes to version: v4 only" do
    v3_chat = Chat.create!(version: "v3", title: "v3 chat")
    v4_chat = V4::ChatAgent.create!(version: "v4")
    v4_chat.update!(title: "v4 chat")

    get v4_chats_path
    assert_response :success
    assert_includes @response.body, "v4 chat"
    refute_includes @response.body, "v3 chat"
  end

  test "create sets version: v4 and redirects to show" do
    assert_difference -> { Chat.where(version: "v4").count }, 1 do
      post v4_chats_path
    end
    chat = Chat.where(version: "v4").order(:created_at).last
    assert_redirected_to v4_chat_path(chat)
  end

  test "show renders merged message + consolidation-event timeline" do
    chat = V4::ChatAgent.create!(version: "v4")
    msg = chat.messages.create!(role: "user", content: "hello", model_id: nil)
    event = ConsolidationEvent.create!(
      chat: chat, user_message_count: 15,
      saves_count: 1, updates_count: 0, deletes_count: 0, summary_operations: []
    )

    get v4_chat_path(chat)
    assert_response :success
    assert_includes @response.body, "hello"
  end

  test "destroy removes chat and cascades consolidation events" do
    chat = V4::ChatAgent.create!(version: "v4")
    ConsolidationEvent.create!(
      chat: chat, user_message_count: 15,
      saves_count: 0, updates_count: 0, deletes_count: 0, summary_operations: []
    )

    assert_difference -> { Chat.count }, -1 do
      assert_difference -> { ConsolidationEvent.count }, -1 do
        delete v4_chat_path(chat)
      end
    end
    assert_redirected_to v4_chats_path
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/controllers/v4/chats_controller_test.rb`
Expected: FAIL ("uninitialized constant V4::ChatsController" or a routing error about a missing controller).

- [ ] **Step 3: Create `V4::ChatsController`**

Create `app/controllers/v4/chats_controller.rb`:

```ruby
module V4
  class ChatsController < ApplicationController
    before_action :set_chat, only: %i[show destroy]

    def index
      @chats = Chat.where(version: "v4").order(updated_at: :desc)
    end

    def show
      @chats    = Chat.where(version: "v4").order(updated_at: :desc)
      @messages = @chat.messages.order(:created_at)
      @events   = @chat.consolidation_events.order(:created_at)
      @timeline = (@messages.to_a + @events.to_a).sort_by(&:created_at)
      @memories = V3::MemoryStore.new.load_all
    end

    def create
      chat = V4::ChatAgent.create!(version: "v4")
      redirect_to v4_chat_path(chat)
    end

    def destroy
      @chat.destroy
      redirect_to v4_chats_path
    end

    private

    def set_chat
      @chat = Chat.where(version: "v4").find(params[:id])
    end
  end
end
```

- [ ] **Step 4: Run tests and confirm pass**

Run: `bin/rails test test/controllers/v4/chats_controller_test.rb`
Expected: some tests pass (index, create, destroy) but `show` may fail because V4 views don't exist yet. That's fine — the show-view failures are addressed in Task 10.

If `show` test fails with `ActionView::MissingTemplate`, mark the test pending for now by adding `skip "show view implemented in Task 10"` at the top of the show test, OR accept the failure here and fix it in Task 10 verification. Prefer the latter: do NOT skip; let Task 10 green it.

For this task's commit to be clean, do commit even if `show` test fails — the failure is expected and resolved in Task 10.

- [ ] **Step 5: Commit**

```bash
git add app/controllers/v4/chats_controller.rb test/controllers/v4/chats_controller_test.rb
git commit -m "feat(v4): ChatsController scoped to version=v4"
```

---

## Task 9: `V4::MessagesController`

Dispatches to `V4::ChatAgent`; on every 15th user message, enqueues `V4::ConsolidateMemoriesJob`.

**Files:**
- Create: `app/controllers/v4/messages_controller.rb`
- Create: `test/controllers/v4/messages_controller_test.rb`

- [ ] **Step 1: Write the failing controller test**

Create `test/controllers/v4/messages_controller_test.rb`:

```ruby
require "test_helper"

class V4::MessagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @chat = V4::ChatAgent.create!(version: "v4")
  end

  test "dispatches to V4::ChatAgent and renders Turbo stream response" do
    RubyLLMStub.script(V4::ChatAgent) do |turn|
      turn.text("hello back")
    end

    post v4_chat_messages_path(@chat),
         params: {content: "hi"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_response :success
    assert_match(/hello back/, @response.body)
  end

  test "does NOT enqueue consolidation before 15th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |turn| turn.text("ok") }
    14.times { @chat.messages.create!(role: "user", content: "u", model_id: nil) }

    # This next message will be the 15th — but this test posts ONE short of that
    @chat.messages.last.destroy if @chat.messages.count == 14  # ensure count is 13
    while @chat.messages.where(role: "user").count > 13
      @chat.messages.where(role: "user").first.destroy
    end

    assert_no_enqueued_jobs only: V4::ConsolidateMemoriesJob do
      post v4_chat_messages_path(@chat),
           params: {content: "fourteenth"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "enqueues consolidation on the 15th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |turn| turn.text("ok") }
    14.times { @chat.messages.create!(role: "user", content: "u", model_id: nil) }

    assert_enqueued_with(
      job: V4::ConsolidateMemoriesJob,
      args: [{chat_id: @chat.id, boundary_user_count: 15}]
    ) do
      post v4_chat_messages_path(@chat),
           params: {content: "fifteenth"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "does NOT enqueue on the 16th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |turn| turn.text("ok") }
    15.times { @chat.messages.create!(role: "user", content: "u", model_id: nil) }

    assert_no_enqueued_jobs only: V4::ConsolidateMemoriesJob do
      post v4_chat_messages_path(@chat),
           params: {content: "sixteenth"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "enqueues again on the 30th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |turn| turn.text("ok") }
    29.times { @chat.messages.create!(role: "user", content: "u", model_id: nil) }

    assert_enqueued_with(
      job: V4::ConsolidateMemoriesJob,
      args: [{chat_id: @chat.id, boundary_user_count: 30}]
    ) do
      post v4_chat_messages_path(@chat),
           params: {content: "thirtieth"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/controllers/v4/messages_controller_test.rb`
Expected: FAIL ("uninitialized constant V4::MessagesController" or routing error).

- [ ] **Step 3: Create `V4::MessagesController`**

Create `app/controllers/v4/messages_controller.rb`:

```ruby
module V4
  class MessagesController < ApplicationController
    CONSOLIDATION_EVERY_N_USER_MESSAGES = 15

    def create
      @chat = Chat.where(version: "v4").find(params[:chat_id])
      content = params.require(:content)

      assign_title_if_blank(content)

      V4::ChatAgent.find(@chat.id).ask(content)

      ordered            = @chat.messages.order(:created_at)
      @assistant_message = ordered.where(role: "assistant").last
      @user_message      = ordered.where(role: "user").last
      @memories          = V3::MemoryStore.new.load_all

      maybe_enqueue_consolidation

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v4_chat_path(@chat) }
      end
    rescue RubyLLM::Error => e
      @error = e.message
      render :error, status: :service_unavailable, formats: [:turbo_stream]
    end

    private

    def assign_title_if_blank(content)
      return if @chat.title.present?
      @chat.update!(title: content.to_s.split.first(10).join(" ").truncate(60))
    end

    def maybe_enqueue_consolidation
      user_count = @chat.messages.where(role: "user").count
      return unless user_count.positive? && (user_count % CONSOLIDATION_EVERY_N_USER_MESSAGES).zero?

      V4::ConsolidateMemoriesJob.perform_later(
        chat_id: @chat.id,
        boundary_user_count: user_count
      )
    end
  end
end
```

- [ ] **Step 4: Run tests and confirm pass (partial)**

Run: `bin/rails test test/controllers/v4/messages_controller_test.rb`
Expected: the enqueue-timing tests green. The Turbo-stream-rendering test will fail because `create.turbo_stream.erb` doesn't exist yet — that's fine; it's addressed in Task 10.

- [ ] **Step 5: Commit**

```bash
git add app/controllers/v4/messages_controller.rb test/controllers/v4/messages_controller_test.rb
git commit -m "feat(v4): MessagesController with consolidation enqueue on 15-msg boundary"
```

---

## Task 10: V4 chat views (index, show, message partial, composer, sidebar, turbo stream)

V4 views are copies of V3's with route helpers swapped (`v3_chat_path` → `v4_chat_path`, `v3_chat_messages_path` → `v4_chat_messages_path`). The consolidation chip partial at `app/views/v3/chats/_consolidation_chip.html.erb` is rendered directly — no V4 copy. The memories panel renders `v3/memories/panel` directly too.

**Files:**
- Create: `app/views/v4/chats/index.html.erb`
- Create: `app/views/v4/chats/show.html.erb`
- Create: `app/views/v4/chats/_message.html.erb`
- Create: `app/views/v4/chats/_composer.html.erb`
- Create: `app/views/v4/chats/_sidebar.html.erb`
- Create: `app/views/v4/messages/create.turbo_stream.erb`
- Create: `app/views/v4/messages/error.turbo_stream.erb`

- [ ] **Step 1: Copy V3 chat views to V4, swapping route helpers**

The authoritative reference is the corresponding V3 view. For each file below, copy from V3 and replace `v3_` route helpers with `v4_`. Do not change layout, CSS classes, Stimulus controller references, or any other non-routing logic.

**`app/views/v4/chats/index.html.erb`** — mirror `app/views/v3/chats/index.html.erb`, replacing:
- `v3_chats_path` → `v4_chats_path`
- `v3_chat_path(...)` → `v4_chat_path(...)`

**`app/views/v4/chats/show.html.erb`** — mirror `app/views/v3/chats/show.html.erb`, replacing:
- All `v3_` route helpers → `v4_` equivalents.
- Keep the render of `v3/memories/panel` unchanged (no V4 copy).
- Keep the render of `v3/chats/consolidation_chip` unchanged (no V4 copy).
- Change `render "v3/chats/message"` → `render "v4/chats/message"` (V4 has its own message partial).
- Change `render "v3/chats/sidebar"` → `render "v4/chats/sidebar"`.
- Change `render "v3/chats/composer"` → `render "v4/chats/composer"`.

**`app/views/v4/chats/_message.html.erb`** — exact copy of `app/views/v3/chats/_message.html.erb`. No changes (the partial's content is route-agnostic; it only renders message content).

**`app/views/v4/chats/_composer.html.erb`** — mirror `app/views/v3/chats/_composer.html.erb`, replacing:
- `v3_chat_messages_path(...)` → `v4_chat_messages_path(...)`

**`app/views/v4/chats/_sidebar.html.erb`** — mirror `app/views/v3/chats/_sidebar.html.erb`, replacing:
- `v3_chats_path` → `v4_chats_path`
- `v3_chat_path(...)` → `v4_chat_path(...)`

**`app/views/v4/messages/create.turbo_stream.erb`** — mirror `app/views/v3/messages/create.turbo_stream.erb`, replacing any partial references that target V3 with V4 equivalents. The two partials rendered inside this stream are `v4/chats/message` (for the new user and assistant messages) and optionally `v4/chats/composer` if the composer is re-rendered. Keep `v3/memories/panel` as-is if that partial is re-rendered for the memory panel update.

**`app/views/v4/messages/error.turbo_stream.erb`** — mirror `app/views/v3/messages/error.turbo_stream.erb`, same rules.

If any of the above V3 view files don't exist (because V3's implementation took a different path), use the V2 equivalents (`app/views/v2/chats/...`) as the template, applying the same route-helper substitutions (`v2_` → `v4_`).

- [ ] **Step 2: Run all V4 tests**

Run: `bin/rails test test/controllers/v4/ test/tools/v4/ test/agents/v4/ test/jobs/v4/`
Expected: all green, including the previously-failing `show` test from Task 8 and the Turbo-stream test from Task 9.

- [ ] **Step 3: Manual smoke test**

Start the server: `bin/rails server`
Visit `http://localhost:3000/v4/chats`, click "New chat", send a message, and verify:
- The message appears in the thread.
- The memories panel on the right renders (linking to `/v3/memories/...`).
- The sidebar shows the new chat.
- No errors in the server log.

(This is a smoke check, not a test requirement — just to confirm nothing's obviously broken.)

- [ ] **Step 4: Commit**

```bash
git add app/views/v4/
git commit -m "feat(v4): chat views (index, show, message, composer, sidebar, turbo stream)"
```

---

## Task 11: System test — V4 golden path + release gate

One end-to-end system test covering the V4 golden path, plus a full suite run as the release gate.

**Files:**
- Create: `test/system/v4/chat_flow_test.rb`

- [ ] **Step 1: Write the system test**

Create `test/system/v4/chat_flow_test.rb`:

```ruby
require "application_system_test_case"

class V4::ChatFlowTest < ApplicationSystemTestCase
  test "golden path: new chat, 14 messages, 15th triggers consolidation, chip appears" do
    # Seed a memory so the lean index isn't empty
    V3::MemoryStore.new.upsert(
      :user, "role",
      description: "Senior developer",
      body:        "The user is a senior developer at CM42.",
      provenance:  nil
    )

    # Script 15 chat turns. Turn 14 has the agent call load_memory.
    RubyLLMStub.script(V4::ChatAgent) do |session|
      14.times { session.turn { |t| t.text("ack") } }
      session.turn do |t|
        t.tool_call(:load_memory, {type: "user", slug: "role"})
        t.text("I remembered: The user is a senior developer at CM42.")
      end
    end

    # Script the consolidation
    RubyLLMStub.script(V4::ConsolidationAgent) do |turn|
      turn.tool_call(:save_memory, {
        type: "user", slug: "role",
        description: "Senior dev at CM42",
        body:        "Senior dev at CM42 (tightened via consolidation)."
      })
      turn.text("done")
    end

    visit "/v4/chats"
    click_on "New chat"

    # Send 14 user messages
    14.times do |i|
      fill_in "content", with: "message #{i + 1}"
      click_on "Send"
      assert_text "ack", count: i + 1, wait: 5
    end

    # 15th message — triggers load_memory + triggers consolidation job
    fill_in "content", with: "message 15"
    click_on "Send"

    assert_text "I remembered: The user is a senior developer at CM42.", wait: 5

    # Run enqueued jobs so the consolidation chip appears
    perform_enqueued_jobs

    # Chip should be visible in the thread
    assert_text(/consolidat/i, wait: 5)

    # tool_calls table should have a load_memory row for this chat
    chat = Chat.where(version: "v4").last
    assert chat.messages.flat_map(&:tool_calls).any? { |tc| tc.name.to_s == "load_memory" },
           "expected a load_memory tool call in the transcript"
  end
end
```

Note: the exact DOM/button labels (`"New chat"`, `"Send"`, `content`) must match what V4's views render. If the V3 golden-path system test uses different labels, mirror those. `perform_enqueued_jobs` is available via `include ActiveJob::TestHelper` — if not already in `ApplicationSystemTestCase`, add it in the test file with `include ActiveJob::TestHelper` at the top of the class.

- [ ] **Step 2: Run the system test**

Run: `bin/rails test:system test/system/v4/chat_flow_test.rb`
Expected: green.

If the test fails on DOM selectors, adjust to match the actual V4 view output and commit the fix. If it fails on stubbing shape (e.g., `session.turn` vs `turn.text` per-turn scripting), mirror the pattern used in the V3 golden-path system test (`test/system/v3/chat_flow_test.rb`).

- [ ] **Step 3: Run the full test suite as the release gate**

Run: `bin/rails test && bin/rails test:system`
Expected: all green across V1, V2, V3, V4. No regressions in any prior version.

If any V1/V2/V3 test fails, stop and investigate — V4 should not have touched any V1/V2/V3 code beyond the two additive methods on `V3::MemoryStore` (which have their own tests that must remain green).

- [ ] **Step 4: Tag the release**

```bash
git tag v4.0.0 -m "Memory Bank V4: lean index + on-demand memory fetch"
```

- [ ] **Step 5: Commit the system test**

```bash
git add test/system/v4/chat_flow_test.rb
git commit -m "test(v4): golden-path system test for lean index + load_memory"
```

---

## Self-review checklist

After completing all tasks, verify:

- [ ] Every spec section (§1–§12) has at least one corresponding task.
- [ ] No V1/V2/V3 behavior regressed — all prior tests still green.
- [ ] `V3::MemoryStore` has `render_index_for_prompt` and `render_subset_for_prompt` in addition to all prior methods; prior-method tests still pass.
- [ ] `V4::Tools::LoadMemory` returns body only (no description / provenance / timestamps).
- [ ] `V4::ChatAgent`'s prompt interpolates the lean index (not full bodies); contains the "Reading memories" guidance.
- [ ] `V4::ConsolidationAgent`'s prompt has both `%{touched_memories_full}` and `%{untouched_memory_index}` sections and they don't overlap.
- [ ] `V4::ConsolidateMemoriesJob` is idempotent on `(chat_id, boundary_user_count)` and handles the error path by persisting `error:` + broadcasting a warning chip.
- [ ] `V4::ChatsController` scopes to `version: "v4"`; `#create` sets `version: "v4"`.
- [ ] `V4::MessagesController` enqueues on every multiple-of-15 user message, not on other turns.
- [ ] Routes include `namespace :v4 do ... end` with chats + messages only (no memories routes).
- [ ] V4 views reference V4 route helpers; consolidation chip and memories panel renders still point at `v3/` partials.
- [ ] `test/system/v4/chat_flow_test.rb` green end-to-end.
