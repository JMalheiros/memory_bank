# Memory Bank V2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship V2 — periodic memory consolidation every 15 user messages via a background job + a separate `V2::ConsolidationAgent`, plus structural compression on inline `save_memory` calls (length cap, whitespace normalization, Jaccard similarity short-circuit). V2 is **additive**: V1 routes, controllers, agent, tools, and views are untouched.

**Architecture:** A new `V2::ChatAgent` mirrors V1's chat agent but points at `V2::Tools::SaveMemory` / `V2::Tools::DeleteMemory`, which enforce the compression rules. A new `V2::ConsolidationAgent` (no `chat_model`) is invoked by `V2::ConsolidateMemoriesJob`, enqueued by `V2::MessagesController#create` whenever the chat's user-message count hits a positive multiple of 15. Each run persists a `ConsolidationEvent` row and broadcasts Turbo Streams: a consolidation chip appended to the chat thread and a replace of the memories panel. `V1::MemoryStore` is reused unchanged.

**Tech Stack:** Ruby 4.0.1, Rails 8.1.3, SQLite + Solid Queue, RubyLLM 1.14, Gemini 2.5 Flash, Hotwire (Turbo + Stimulus), Propshaft, Minitest.

**Spec:** `docs/superpowers/specs/2026-04-22-memory-bank-v2-design.md`

**Implementation guidance:**
- Tests first. Every task that adds behavior has a failing test before implementation.
- Commit after each task. Keep commits small.
- Gemini is never called in tests — the `RubyLLMStub` (built in V1 at `test/support/ruby_llm_stub.rb`) is extended in Task 10 to script `V2::ConsolidationAgent` alongside the existing `V2::ChatAgent` support.
- Do not modify anything under `app/.../v1/`, `test/.../v1/`, or the V1 route block. V1 is frozen.

---

## Task 1: Migration and model for `consolidation_events`

**Files:**
- Create: `db/migrate/YYYYMMDDHHMMSS_create_consolidation_events.rb`
- Create: `app/models/consolidation_event.rb`
- Create: `test/models/consolidation_event_test.rb`

- [ ] **Step 1: Write the failing test**

`test/models/consolidation_event_test.rb`:

```ruby
require "test_helper"

class ConsolidationEventTest < ActiveSupport::TestCase
  setup { @chat = Chat.create!(version: "v2") }

  test "persists the boundary and op counters" do
    event = ConsolidationEvent.create!(
      chat: @chat,
      user_message_count: 15,
      saves_count: 2,
      updates_count: 1,
      deletes_count: 1,
      summary_operations: [{op: "save", type: "user", slug: "role"}]
    )
    assert event.persisted?
    assert_equal 15, event.user_message_count
    assert_equal [{"op" => "save", "type" => "user", "slug" => "role"}], event.summary_operations
  end

  test "boundary is unique per chat" do
    ConsolidationEvent.create!(chat: @chat, user_message_count: 15)
    duplicate = ConsolidationEvent.new(chat: @chat, user_message_count: 15)
    refute duplicate.valid? # unique index + validation
  end

  test "requires chat and user_message_count" do
    event = ConsolidationEvent.new
    refute event.valid?
    assert_includes event.errors.attribute_names, :chat
    assert_includes event.errors.attribute_names, :user_message_count
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/models/consolidation_event_test.rb`
Expected: FAIL (`uninitialized constant ConsolidationEvent`).

- [ ] **Step 3: Generate the migration**

Run: `bin/rails generate migration CreateConsolidationEvents`
Then replace the generated file's contents with:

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

- [ ] **Step 4: Migrate**

Run: `bin/rails db:migrate`
Expected: Table created.

- [ ] **Step 5: Implement the model**

`app/models/consolidation_event.rb`:

```ruby
class ConsolidationEvent < ApplicationRecord
  belongs_to :chat

  validates :user_message_count, presence: true, numericality: { greater_than: 0 }
  validates :user_message_count, uniqueness: { scope: :chat_id }
end
```

- [ ] **Step 6: Run the tests**

Run: `bin/rails test test/models/consolidation_event_test.rb`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add db/migrate/*_create_consolidation_events.rb db/schema.rb app/models/consolidation_event.rb test/models/consolidation_event_test.rb
git commit -m "feat(v2): ConsolidationEvent model + table"
```

---

## Task 2: Wire `Chat has_many :consolidation_events`

**Files:**
- Modify: `app/models/chat.rb`
- Modify: `test/models/chat_test.rb`

- [ ] **Step 1: Add a failing test**

Append to `test/models/chat_test.rb`:

```ruby
  test "destroys dependent consolidation_events" do
    chat = Chat.create!(version: "v2")
    ConsolidationEvent.create!(chat: chat, user_message_count: 15)
    assert_difference -> { ConsolidationEvent.count }, -1 do
      chat.destroy
    end
  end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/models/chat_test.rb -n /consolidation/`
Expected: FAIL (no `consolidation_events` association).

- [ ] **Step 3: Add the association**

Edit `app/models/chat.rb`:

```ruby
class Chat < ApplicationRecord
  acts_as_chat
  has_many :consolidation_events, dependent: :destroy
end
```

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/models/chat_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/models/chat.rb test/models/chat_test.rb
git commit -m "feat(v2): Chat has_many :consolidation_events, dependent: :destroy"
```

---

## Task 3: `V2::Tools::SaveMemory` — body length cap

**Files:**
- Create: `app/tools/v2/tools/save_memory.rb`
- Create: `test/tools/v2/tools/save_memory_test.rb`

**Autoload note:** Zeitwerk treats `app/tools` as an autoload root. Path `app/tools/v2/tools/save_memory.rb` maps to constant `V2::Tools::SaveMemory` — this mirrors V1's layout. The extra `tools/` directory is required for the `Tools::` namespace.

- [ ] **Step 1: Write failing tests**

`test/tools/v2/tools/save_memory_test.rb`:

```ruby
require "test_helper"

class V2::Tools::SaveMemoryTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "creates a new entry and returns {ok: true, created: true}" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "Senior Ruby engineer", body: "Works at CM42."
      )
      assert_equal({ok: true, type: "user", slug: "role", created: true}, result)
    end
  end

  test "rejects body longer than 500 chars" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "x" * 501
      )
      refute result[:ok]
      assert_match(/body too long/i, result[:error])
    end
  end

  test "accepts body exactly 500 chars" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "x" * 500
      )
      assert result[:ok]
    end
  end

  test "rejects unknown type (inherited from V1 shape)" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "nope", slug: "x", description: "d", body: "b"
      )
      refute result[:ok]
      assert_match(/unknown type/i, result[:error])
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/tools/v2/tools/save_memory_test.rb`
Expected: FAIL (`uninitialized constant V2::Tools`).

- [ ] **Step 3: Implement the tool with length cap only**

`app/tools/v2/tools/save_memory.rb`:

```ruby
module V2
  module Tools
    class SaveMemory < RubyLLM::Tool
      MAX_BODY_CHARS = 500

      description <<~DESC
        Save a memory so it persists across future chats. Use when the user
        reveals a durable fact. A separate consolidation pass runs every 15
        user messages and will review/compress saved memory, so keep each
        save focused on one clear fact. Body must be <= 500 chars; the tool
        will reject anything longer.
      DESC

      param :type,        type: :string, desc: "One of: user, feedback, project, reference"
      param :slug,        type: :string, desc: "Short stable id within the type, 1-64 chars"
      param :description, type: :string, desc: "One-line hook for future retrieval (<= 140 chars)"
      param :body,        type: :string, desc: "Memory content, Markdown allowed, <= 500 chars"

      def execute(type:, slug:, description:, body:)
        type_sym = type.to_s.to_sym
        return err("unknown type: #{type.inspect}") unless V1::MemoryStore::TYPES.include?(type_sym)
        return err("slug must be 1-64 chars")       unless slug.is_a?(String) && (1..64).cover?(slug.length)
        return err("description required")          if description.to_s.strip.empty?
        return err("body required")                 if body.to_s.strip.empty?
        return err("body too long (max #{MAX_BODY_CHARS} chars); rewrite more tightly") if body.to_s.length > MAX_BODY_CHARS

        store   = V1::MemoryStore.new
        existed = !store.find(type_sym, slug).nil?
        store.upsert(type_sym, slug, description: description, body: body)

        {ok: true, type: type, slug: slug, created: !existed}
      rescue => e
        Rails.logger.error("[V2::Tools::SaveMemory] #{e.class}: #{e.message}")
        err("internal_error: #{e.message}")
      end

      private

      def err(message) = {ok: false, error: message}
    end
  end
end
```

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/tools/v2/tools/save_memory_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/tools/v2/tools/save_memory.rb test/tools/v2/tools/save_memory_test.rb
git commit -m "feat(v2): SaveMemory tool with 500-char body cap"
```

---

## Task 4: `V2::Tools::SaveMemory` — whitespace normalization

**Files:**
- Modify: `app/tools/v2/tools/save_memory.rb`
- Modify: `test/tools/v2/tools/save_memory_test.rb`

- [ ] **Step 1: Add failing tests**

Append inside `V2::Tools::SaveMemoryTest`:

```ruby
  test "collapses runs of blank lines to a single blank line" do
    with_tmp_memory_root do
      V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "first line\n\n\n\nsecond line"
      )
      stored = V1::MemoryStore.new.find(:user, "role").body
      assert_includes stored, "first line\n\nsecond line"
      refute_match(/\n\n\n/, stored)
    end
  end

  test "strips trailing whitespace from each line" do
    with_tmp_memory_root do
      V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "hello   \nworld   "
      )
      stored = V1::MemoryStore.new.find(:user, "role").body
      refute_match(/ +\n/, stored)
      refute_match(/ +\z/, stored.strip + "\n")
    end
  end

  test "trims leading and trailing blank lines" do
    with_tmp_memory_root do
      V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "\n\n  hello\n\n"
      )
      stored = V1::MemoryStore.new.find(:user, "role").body.strip
      assert_equal "hello", stored
    end
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/tools/v2/tools/save_memory_test.rb -n /whitespace|blank|trailing|leading|collapses|strips|trims/`
Expected: FAIL on at least one.

- [ ] **Step 3: Add normalization**

In `app/tools/v2/tools/save_memory.rb`, add a private `normalize_body` method and call it before `store.upsert`:

```ruby
      def execute(type:, slug:, description:, body:)
        type_sym = type.to_s.to_sym
        return err("unknown type: #{type.inspect}") unless V1::MemoryStore::TYPES.include?(type_sym)
        return err("slug must be 1-64 chars")       unless slug.is_a?(String) && (1..64).cover?(slug.length)
        return err("description required")          if description.to_s.strip.empty?
        return err("body required")                 if body.to_s.strip.empty?
        return err("body too long (max #{MAX_BODY_CHARS} chars); rewrite more tightly") if body.to_s.length > MAX_BODY_CHARS

        normalized_body = normalize_body(body)

        store   = V1::MemoryStore.new
        existed = !store.find(type_sym, slug).nil?
        store.upsert(type_sym, slug, description: description, body: normalized_body)

        {ok: true, type: type, slug: slug, created: !existed}
      rescue => e
        Rails.logger.error("[V2::Tools::SaveMemory] #{e.class}: #{e.message}")
        err("internal_error: #{e.message}")
      end

      private

      def err(message) = {ok: false, error: message}

      def normalize_body(raw)
        raw.to_s
           .gsub(/[ \t]+(?=\n)/, "")   # strip trailing spaces/tabs on each line
           .gsub(/\n{3,}/, "\n\n")     # collapse blank-line runs
           .gsub(/\A\s*\n/, "")        # trim leading blank lines
           .gsub(/\n\s*\z/, "\n")      # trim trailing blank lines (keep exactly one newline? actually rstrip)
           .rstrip
      end
```

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/tools/v2/tools/save_memory_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/tools/v2/tools/save_memory.rb test/tools/v2/tools/save_memory_test.rb
git commit -m "feat(v2): SaveMemory whitespace normalization"
```

---

## Task 5: `V2::Tools::SaveMemory` — similarity short-circuit

**Files:**
- Modify: `app/tools/v2/tools/save_memory.rb`
- Modify: `test/tools/v2/tools/save_memory_test.rb`

- [ ] **Step 1: Add failing tests**

Append inside `V2::Tools::SaveMemoryTest`:

```ruby
  test "returns skipped: true when body is identical to stored" do
    with_tmp_memory_root do
      tool = V2::Tools::SaveMemory.new
      tool.execute(type: "user", slug: "role", description: "d", body: "hello world")
      result = tool.execute(type: "user", slug: "role", description: "d", body: "hello world")
      assert_equal({ok: true, type: "user", slug: "role", created: false, skipped: true}, result)
    end
  end

  test "returns skipped: true when body has >= 80% Jaccard similarity to stored" do
    with_tmp_memory_root do
      tool = V2::Tools::SaveMemory.new
      tool.execute(type: "user", slug: "role", description: "d", body: "one two three four five six seven eight nine ten")
      result = tool.execute(type: "user", slug: "role", description: "d", body: "one two three four five six seven eight nine")
      assert result[:skipped], "expected skipped on 90% similar body, got #{result.inspect}"
    end
  end

  test "does not skip when similarity is below 80%" do
    with_tmp_memory_root do
      tool = V2::Tools::SaveMemory.new
      tool.execute(type: "user", slug: "role", description: "d", body: "one two three four five")
      result = tool.execute(type: "user", slug: "role", description: "d", body: "six seven eight nine ten")
      refute result[:skipped]
      assert_equal false, result[:created]  # existing slug, real update
    end
  end

  test "does not skip when slug is new" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "hello world"
      )
      assert_equal true, result[:created]
      refute result[:skipped]
    end
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/tools/v2/tools/save_memory_test.rb -n /skip|similarity/`
Expected: FAIL.

- [ ] **Step 3: Implement Jaccard short-circuit**

In `app/tools/v2/tools/save_memory.rb`:

```ruby
      SIMILARITY_THRESHOLD = 0.80

      # ... inside execute, between normalization and upsert ...

      def execute(type:, slug:, description:, body:)
        type_sym = type.to_s.to_sym
        return err("unknown type: #{type.inspect}") unless V1::MemoryStore::TYPES.include?(type_sym)
        return err("slug must be 1-64 chars")       unless slug.is_a?(String) && (1..64).cover?(slug.length)
        return err("description required")          if description.to_s.strip.empty?
        return err("body required")                 if body.to_s.strip.empty?
        return err("body too long (max #{MAX_BODY_CHARS} chars); rewrite more tightly") if body.to_s.length > MAX_BODY_CHARS

        normalized_body = normalize_body(body)

        store    = V1::MemoryStore.new
        existing = store.find(type_sym, slug)

        if existing && jaccard(existing.body, normalized_body) >= SIMILARITY_THRESHOLD
          return {ok: true, type: type, slug: slug, created: false, skipped: true}
        end

        store.upsert(type_sym, slug, description: description, body: normalized_body)
        {ok: true, type: type, slug: slug, created: existing.nil?}
      rescue => e
        Rails.logger.error("[V2::Tools::SaveMemory] #{e.class}: #{e.message}")
        err("internal_error: #{e.message}")
      end

      private

      # ... existing normalize_body / err ...

      def jaccard(a, b)
        tokens_a = tokenize(a)
        tokens_b = tokenize(b)
        return 1.0 if tokens_a.empty? && tokens_b.empty?
        return 0.0 if tokens_a.empty? || tokens_b.empty?
        (tokens_a & tokens_b).size.to_f / (tokens_a | tokens_b).size
      end

      def tokenize(str)
        str.to_s.downcase.split(/\s+/).reject(&:empty?).to_set
      end
```

Also add `require "set"` near the top of the file if it isn't already imported.

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/tools/v2/tools/save_memory_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/tools/v2/tools/save_memory.rb test/tools/v2/tools/save_memory_test.rb
git commit -m "feat(v2): SaveMemory Jaccard similarity short-circuit"
```

---

## Task 6: `V2::Tools::DeleteMemory`

**Files:**
- Create: `app/tools/v2/tools/delete_memory.rb`
- Create: `test/tools/v2/tools/delete_memory_test.rb`

- [ ] **Step 1: Write failing tests**

`test/tools/v2/tools/delete_memory_test.rb`:

```ruby
require "test_helper"

class V2::Tools::DeleteMemoryTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "removes an existing entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "d", body: "b")
      result = V2::Tools::DeleteMemory.new.execute(type: "user", slug: "role")
      assert_equal({ok: true, type: "user", slug: "role"}, result)
      assert_nil V1::MemoryStore.new.find(:user, "role")
    end
  end

  test "returns not_found for missing slug" do
    with_tmp_memory_root do
      result = V2::Tools::DeleteMemory.new.execute(type: "user", slug: "ghost")
      refute result[:ok]
      assert_equal "not_found", result[:error]
    end
  end

  test "rejects unknown type" do
    with_tmp_memory_root do
      result = V2::Tools::DeleteMemory.new.execute(type: "nope", slug: "x")
      refute result[:ok]
      assert_match(/unknown type/i, result[:error])
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/tools/v2/tools/delete_memory_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement**

`app/tools/v2/tools/delete_memory.rb`:

```ruby
module V2
  module Tools
    class DeleteMemory < RubyLLM::Tool
      description <<~DESC
        Delete a previously saved memory. Use when the user says to forget
        something, when an entry is no longer accurate, or during the
        consolidation pass to remove duplicates or stale entries.
      DESC

      param :type, type: :string, desc: "One of: user, feedback, project, reference"
      param :slug, type: :string, desc: "Slug of the memory to delete"

      def execute(type:, slug:)
        type_sym = type.to_s.to_sym
        return {ok: false, error: "unknown type: #{type.inspect}"} unless V1::MemoryStore::TYPES.include?(type_sym)

        if V1::MemoryStore.new.delete(type_sym, slug)
          {ok: true, type: type, slug: slug}
        else
          {ok: false, error: "not_found"}
        end
      rescue => e
        Rails.logger.error("[V2::Tools::DeleteMemory] #{e.class}: #{e.message}")
        {ok: false, error: "internal_error: #{e.message}"}
      end
    end
  end
end
```

- [ ] **Step 4: Run the tests**

Run: `bin/rails test test/tools/v2/tools/delete_memory_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/tools/v2/tools/delete_memory.rb test/tools/v2/tools/delete_memory_test.rb
git commit -m "feat(v2): DeleteMemory tool"
```

---

## Task 7: `V2::ChatAgent`

**Files:**
- Create: `app/agents/v2/chat_agent.rb`
- Create: `app/agents/v2/chat_agent.prompt.md`
- Create: `test/agents/v2/chat_agent_test.rb`

- [ ] **Step 1: Prompt template**

`app/agents/v2/chat_agent.prompt.md`:

```markdown
You are Memory Bank, a personal chat assistant with a persistent, file-based memory system.

Today's date: %{current_date}

You have two tools: `save_memory` and `delete_memory`. Call them whenever the user reveals a durable fact about themselves, a preference about how you collaborate, an ongoing project, or a reference to an external resource. When the user asks you to forget something, call `delete_memory`.

A separate consolidation pass runs automatically every 15 user messages and will review, compress, and merge what you've saved. Because of that:

- Keep each `save_memory` call focused on one clear fact. Don't bundle unrelated things into a single body.
- Be concise. Bodies longer than 500 characters will be rejected and you'll be asked to rewrite.
- Don't repeatedly re-save the same fact with minor wording changes — the tool will detect near-duplicates and skip them silently.

Use these types:
- `user` — who the user is (role, skills, responsibilities, knowledge)
- `feedback` — how the user wants to collaborate (corrections, style preferences)
- `project` — ongoing work, deadlines, stakeholders, motivations
- `reference` — pointers to external systems, dashboards, docs

Current memories:

%{memories}
```

- [ ] **Step 2: Write failing tests**

`test/agents/v2/chat_agent_test.rb`:

```ruby
require "test_helper"

class V2::ChatAgentTest < ActiveSupport::TestCase
  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V2::ChatAgent.chat_kwargs[:model]
  end

  test "persists chats through the Chat model" do
    assert_equal Chat, V2::ChatAgent.chat_model
  end

  test "exposes V2 memory tools" do
    tool_definition = V2::ChatAgent.tools
    tools = tool_definition.is_a?(Proc) ? tool_definition.call : tool_definition
    tool_classes = Array(tools).map(&:class)
    assert_includes tool_classes, V2::Tools::SaveMemory
    assert_includes tool_classes, V2::Tools::DeleteMemory
  end

  test "instructions reference the consolidation pass" do
    proc_or_text = V2::ChatAgent.instructions
    rendered = proc_or_text.is_a?(Proc) ? proc_or_text.call : proc_or_text
    assert_match(/consolidation/i, rendered)
    assert_match(/15/, rendered)
  end
end
```

- [ ] **Step 3: Confirm failure**

Run: `bin/rails test test/agents/v2/chat_agent_test.rb`
Expected: FAIL (`uninitialized constant V2::ChatAgent`).

- [ ] **Step 4: Implement the agent**

`app/agents/v2/chat_agent.rb`:

```ruby
module V2
  class ChatAgent < RubyLLM::Agent
    chat_model Chat
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v2/chat_agent.prompt.md")).freeze

    instructions -> {
      format(PROMPT_TEMPLATE,
        current_date: Date.current.iso8601,
        memories: V1::MemoryStore.new.render_for_prompt
      )
    }

    tools do
      [V2::Tools::SaveMemory.new, V2::Tools::DeleteMemory.new]
    end
  end
end
```

- [ ] **Step 5: Run tests**

Run: `bin/rails test test/agents/v2/chat_agent_test.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/agents/v2/chat_agent.rb app/agents/v2/chat_agent.prompt.md test/agents/v2/chat_agent_test.rb
git commit -m "feat(v2): ChatAgent with V2 tools and consolidation-aware prompt"
```

---

## Task 8: `V2::ConsolidationAgent` — class shape

**Files:**
- Create: `app/agents/v2/consolidation_agent.prompt.md`
- Create: `app/agents/v2/consolidation_agent.rb`
- Create: `test/agents/v2/consolidation_agent_test.rb`

This task establishes the class + tools + template. The `consolidate!` class method is added in Task 9.

- [ ] **Step 1: Prompt template**

`app/agents/v2/consolidation_agent.prompt.md`:

```markdown
You are the Memory Bank consolidation agent. You run in the background every 15 user messages of a chat. Your job is to keep the memory store compact and accurate.

You are at user message %{boundary} of this chat.

# Current memory state

%{memory_state}

# Last 15 user messages + assistant replies (window transcript)

%{transcript}

# Tool calls the chat agent made during this window

%{inline_ops}

# Your task

Review the transcript against the current memory. Produce a compact, accurate memory store. You may:

- `save_memory(type, slug, description, body)` — add a new entry or replace an existing one with a tighter/corrected body.
- `delete_memory(type, slug)` — remove an entry the transcript has invalidated or that duplicates another entry.

Rules:

- Do not delete an existing entry unless the transcript explicitly contradicts it or the user asked to forget it. Updating or adding entries to consolidate what the window taught you is fine.
- Prefer fewer, sharper entries over many noisy ones.
- Bodies are capped at 500 characters — the save tool will reject anything longer.
- Near-duplicate saves are silently skipped by the tool; don't worry about re-saving the same fact.

Take all necessary actions via tool calls. When done, respond with a one-sentence summary.
```

- [ ] **Step 2: Write failing tests**

`test/agents/v2/consolidation_agent_test.rb`:

```ruby
require "test_helper"

class V2::ConsolidationAgentTest < ActiveSupport::TestCase
  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V2::ConsolidationAgent.chat_kwargs[:model]
  end

  test "does not configure chat_model (throwaway agent)" do
    assert_nil V2::ConsolidationAgent.chat_model
  end

  test "exposes the V2 memory tools" do
    tool_definition = V2::ConsolidationAgent.tools
    tools = tool_definition.is_a?(Proc) ? tool_definition.call : tool_definition
    tool_classes = Array(tools).map(&:class)
    assert_includes tool_classes, V2::Tools::SaveMemory
    assert_includes tool_classes, V2::Tools::DeleteMemory
  end
end
```

- [ ] **Step 3: Confirm failure**

Run: `bin/rails test test/agents/v2/consolidation_agent_test.rb`
Expected: FAIL.

- [ ] **Step 4: Implement**

`app/agents/v2/consolidation_agent.rb`:

```ruby
module V2
  class ConsolidationAgent < RubyLLM::Agent
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v2/consolidation_agent.prompt.md")).freeze

    tools do
      [V2::Tools::SaveMemory.new, V2::Tools::DeleteMemory.new]
    end
  end
end
```

- [ ] **Step 5: Run the tests**

Run: `bin/rails test test/agents/v2/consolidation_agent_test.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/agents/v2/consolidation_agent.rb app/agents/v2/consolidation_agent.prompt.md test/agents/v2/consolidation_agent_test.rb
git commit -m "feat(v2): ConsolidationAgent shell + prompt template"
```

---

## Task 9: `V2::ConsolidationAgent.consolidate!`

**Files:**
- Modify: `app/agents/v2/consolidation_agent.rb`
- Modify: `test/agents/v2/consolidation_agent_test.rb`

This task adds the class method the job will call. It assembles the context, renders the prompt, runs the LLM, and returns an aggregated result. In production it makes a real Gemini call; in tests it's stubbed by `RubyLLMStub.script_consolidation` (built in Task 10).

- [ ] **Step 1: Add failing tests**

Append inside `V2::ConsolidationAgentTest`:

```ruby
  test "build_context returns memory_state, transcript, inline_ops, boundary" do
    # Arrange: a chat with 3 messages + one tool call by the chat agent
    chat = Chat.create!(version: "v2")
    chat.messages.create!(role: "user",      content: "Hi I'm João")
    assistant = chat.messages.create!(role: "assistant", content: "Nice to meet you.")
    assistant.tool_calls.create!(
      tool_call_id: "call_abc",
      name: "save_memory",
      arguments: {"type" => "user", "slug" => "name", "description" => "n", "body" => "João"}
    )
    chat.messages.create!(role: "user", content: "How are you?")

    context = V2::ConsolidationAgent.build_context(chat: chat, boundary: 15)

    assert_equal 15, context[:boundary]
    assert_kind_of String, context[:memory_state]
    assert_includes context[:transcript], "Hi I'm João"
    assert_includes context[:transcript], "Nice to meet you."
    assert_includes context[:inline_ops], "save_memory"
    assert_includes context[:inline_ops], "João"
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/agents/v2/consolidation_agent_test.rb -n /build_context/`
Expected: FAIL.

- [ ] **Step 3: Implement `build_context` and `consolidate!`**

`app/agents/v2/consolidation_agent.rb`:

```ruby
module V2
  class ConsolidationAgent < RubyLLM::Agent
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v2/consolidation_agent.prompt.md")).freeze

    tools do
      [V2::Tools::SaveMemory.new, V2::Tools::DeleteMemory.new]
    end

    # Public entry point used by V2::ConsolidateMemoriesJob.
    # Returns a Hash: {saves_count:, updates_count:, deletes_count:, summary_operations:}.
    # Raises RubyLLM::Error on LLM failures; the job catches and records the error.
    #
    # Test doubles replace this method via RubyLLMStub.script_consolidation.
    def self.consolidate!(chat:, boundary:)
      context     = build_context(chat: chat, boundary: boundary)
      system_text = format(PROMPT_TEMPLATE,
        boundary:     context[:boundary],
        memory_state: context[:memory_state],
        transcript:   context[:transcript],
        inline_ops:   context[:inline_ops]
      )

      llm_chat = RubyLLM.chat(model: chat_kwargs[:model])
        .with_instructions(system_text)
        .with_tools(*tools.is_a?(Proc) ? tools.call : tools)

      llm_chat.ask("Run the consolidation now.")

      # Pull structured results from tool calls the agent made during this round-trip.
      tool_results = llm_chat.messages.flat_map(&:tool_calls).compact.map(&:result_payload)
      aggregate(tool_results)
    end

    def self.build_context(chat:, boundary:)
      window = window_messages(chat, count: 15)

      {
        boundary:     boundary,
        memory_state: V1::MemoryStore.new.render_for_prompt,
        transcript:   render_transcript(window),
        inline_ops:   render_inline_ops(window)
      }
    end

    def self.window_messages(chat, count:)
      # Find the last `count` user messages and take all messages from the oldest of those onward.
      user_ids = chat.messages.where(role: "user").order(:created_at).last(count).map(&:id)
      return [] if user_ids.empty?
      start_id = user_ids.first
      chat.messages.where("id >= ?", start_id).order(:created_at).to_a
    end

    def self.render_transcript(messages)
      messages
        .reject { |m| m.role == "tool" }
        .map { |m| "#{m.role}: #{m.content.to_s.strip}" }
        .join("\n\n")
    end

    def self.render_inline_ops(messages)
      lines = messages.flat_map(&:tool_calls).compact.map do |tc|
        args = tc.arguments.is_a?(Hash) ? tc.arguments : {}
        "#{tc.name}(#{args.inspect})"
      end
      lines.empty? ? "(none)" : lines.join("\n")
    end

    def self.aggregate(results)
      saves = results.count { |r| r[:ok] && r[:created] == true }
      updates = results.count { |r| r[:ok] && r[:created] == false && !r[:skipped] && r.key?(:created) }
      deletes = results.count { |r| r[:ok] && !r.key?(:created) }  # delete_memory shape: {ok:, type:, slug:}

      operations = results.select { |r| r[:ok] }.map do |r|
        op = if r.key?(:created)
          r[:skipped] ? nil : (r[:created] ? "save" : "update")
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

**Note:** The `llm_chat.messages.flat_map(&:tool_calls).compact.map(&:result_payload)` line assumes RubyLLM 1.14 exposes a tool-call result accessor. If `result_payload` is not the exact method name, adjust to whatever RubyLLM uses (likely `result` or the `ToolCall#arguments` + `ToolCall#result_content` pattern — check `lib/ruby_llm/active_record/tool_call_methods.rb` if unsure). The contract this method exposes to the job (a Hash with the four keys) stays fixed.

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/agents/v2/consolidation_agent_test.rb -n /build_context/`
Expected: PASS. (The `consolidate!` method is exercised end-to-end in Task 11.)

- [ ] **Step 5: Commit**

```bash
git add app/agents/v2/consolidation_agent.rb test/agents/v2/consolidation_agent_test.rb
git commit -m "feat(v2): ConsolidationAgent.consolidate! + build_context"
```

---

## Task 10: Extend `RubyLLMStub` with `script_consolidation`

**Files:**
- Modify: `test/support/ruby_llm_stub.rb`
- Modify: `test/support/ruby_llm_stub_test.rb`

The job calls `V2::ConsolidationAgent.consolidate!(chat:, boundary:)`. In tests we replace that method to run the scripted tool calls against the real `MemoryStore` and return the aggregated hash.

- [ ] **Step 1: Add failing test**

Append to `test/support/ruby_llm_stub_test.rb`:

```ruby
class RubyLLMStubConsolidationTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  teardown { RubyLLMStub.reset_consolidation!(V2::ConsolidationAgent) }

  test "script_consolidation runs scripted tool calls and returns aggregated counts" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "old", description: "d", body: "stale")
      chat = Chat.create!(version: "v2")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "Senior Ruby engineer", body: "Works at CM42."
        t.tool_call V2::Tools::DeleteMemory, type: "user", slug: "old"
      end

      result = V2::ConsolidationAgent.consolidate!(chat: chat, boundary: 15)

      assert_equal 1, result[:saves_count]
      assert_equal 0, result[:updates_count]
      assert_equal 1, result[:deletes_count]
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
      assert_nil V1::MemoryStore.new.find(:user, "old")

      ops = result[:summary_operations]
      assert_equal 2, ops.size
      assert(ops.any? { |o| o[:op] == "save"   && o[:slug] == "role" })
      assert(ops.any? { |o| o[:op] == "delete" && o[:slug] == "old"  })
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/support/ruby_llm_stub_test.rb -n /script_consolidation/`
Expected: FAIL.

- [ ] **Step 3: Extend the stub**

In `test/support/ruby_llm_stub.rb`, add:

```ruby
  @consolidation_scripts = {}

  class << self
    def script_consolidation(agent_class, &block)
      turn = Turn.new
      block.call(turn)
      @consolidation_scripts[agent_class] = turn

      unless agent_class.singleton_class.method_defined?(:__original_consolidate!)
        agent_class.singleton_class.send(:alias_method, :__original_consolidate!, :consolidate!)
      end

      agent_class.define_singleton_method(:consolidate!) do |chat:, boundary:|
        turn    = RubyLLMStub.consolidation_scripts[agent_class]
        results = turn.tool_calls.map { |tc| tc[:tool_class].new.execute(**tc[:args]) }
        RubyLLMStub.aggregate(results)
      end
    end

    def reset_consolidation!(agent_class)
      @consolidation_scripts.delete(agent_class)
      if agent_class.singleton_class.method_defined?(:__original_consolidate!)
        agent_class.singleton_class.send(:alias_method, :consolidate!, :__original_consolidate!)
        agent_class.singleton_class.send(:remove_method, :__original_consolidate!)
      end
    end

    def consolidation_scripts = @consolidation_scripts

    # Mirrors V2::ConsolidationAgent.aggregate so tests never depend on real LLM output.
    def aggregate(results)
      saves   = results.count { |r| r[:ok] && r[:created] == true }
      updates = results.count { |r| r[:ok] && r[:created] == false && !r[:skipped] && r.key?(:created) }
      deletes = results.count { |r| r[:ok] && !r.key?(:created) }

      operations = results.select { |r| r[:ok] }.map do |r|
        op = if r.key?(:created)
          r[:skipped] ? nil : (r[:created] ? "save" : "update")
        else
          "delete"
        end
        op && {op: op, type: r[:type], slug: r[:slug]}
      end.compact

      {saves_count: saves, updates_count: updates, deletes_count: deletes, summary_operations: operations}
    end
  end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/support/ruby_llm_stub_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add test/support/ruby_llm_stub.rb test/support/ruby_llm_stub_test.rb
git commit -m "test(v2): RubyLLMStub.script_consolidation for ConsolidationAgent"
```

---

## Task 11: `V2::ConsolidateMemoriesJob` — happy path

**Files:**
- Create: `app/jobs/v2/consolidate_memories_job.rb`
- Create: `test/jobs/v2/consolidate_memories_job_test.rb`

- [ ] **Step 1: Write failing tests**

`test/jobs/v2/consolidate_memories_job_test.rb`:

```ruby
require "test_helper"

class V2::ConsolidateMemoriesJobTest < ActiveJob::TestCase
  include MemoryStoreHelper

  teardown { RubyLLMStub.reset_consolidation!(V2::ConsolidationAgent) }

  test "creates ConsolidationEvent with correct counts" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "Senior engineer"
      end

      assert_difference -> { ConsolidationEvent.count }, 1 do
        V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
      end

      event = ConsolidationEvent.last
      assert_equal chat.id, event.chat_id
      assert_equal 15,      event.user_message_count
      assert_equal 1,       event.saves_count
      assert_equal 0,       event.updates_count
      assert_equal 0,       event.deletes_count
      assert_nil            event.error
      assert_equal 1,       event.summary_operations.size
    end
  end

  test "is idempotent on (chat_id, boundary) when no error" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")
      ConsolidationEvent.create!(chat: chat, user_message_count: 15)

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) { |t| }

      assert_no_difference -> { ConsolidationEvent.count } do
        V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
      end
    end
  end

  test "no-ops when chat has been deleted" do
    with_tmp_memory_root do
      assert_nothing_raised do
        V2::ConsolidateMemoriesJob.perform_now(chat_id: 999_999, boundary_user_count: 15)
      end
      assert_equal 0, ConsolidationEvent.count
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/jobs/v2/consolidate_memories_job_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement the job (happy path)**

`app/jobs/v2/consolidate_memories_job.rb`:

```ruby
module V2
  class ConsolidateMemoriesJob < ApplicationJob
    queue_as :default
    discard_on RubyLLM::Error

    def perform(chat_id:, boundary_user_count:)
      chat = Chat.find_by(id: chat_id)
      return unless chat

      existing = ConsolidationEvent.find_by(chat_id: chat.id, user_message_count: boundary_user_count)
      return if existing && existing.error.blank?
      existing&.destroy

      result = V2::ConsolidationAgent.consolidate!(chat: chat, boundary: boundary_user_count)

      ConsolidationEvent.create!(
        chat:               chat,
        user_message_count: boundary_user_count,
        saves_count:        result[:saves_count],
        updates_count:      result[:updates_count],
        deletes_count:      result[:deletes_count],
        summary_operations: result[:summary_operations]
      )
    end
  end
end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/jobs/v2/consolidate_memories_job_test.rb -n /correct_counts|idempotent|deleted/`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/jobs/v2/consolidate_memories_job.rb test/jobs/v2/consolidate_memories_job_test.rb
git commit -m "feat(v2): ConsolidateMemoriesJob happy path + idempotency"
```

---

## Task 12: `V2::ConsolidateMemoriesJob` — error path

**Files:**
- Modify: `app/jobs/v2/consolidate_memories_job.rb`
- Modify: `test/jobs/v2/consolidate_memories_job_test.rb`

- [ ] **Step 1: Add failing test**

Append to `V2::ConsolidateMemoriesJobTest`:

```ruby
  test "records error when ConsolidationAgent raises" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")
      V2::ConsolidationAgent.stubs(:consolidate!).raises(RubyLLM::Error.new("boom"))

      V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

      event = ConsolidationEvent.find_by!(chat_id: chat.id, user_message_count: 15)
      assert_equal "boom", event.error
      assert_equal 0, event.saves_count
    end
  end

  test "retries by overwriting a prior errored event" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")
      ConsolidationEvent.create!(chat: chat, user_message_count: 15, error: "previous failure")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "b"
      end

      V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

      event = ConsolidationEvent.find_by!(chat_id: chat.id, user_message_count: 15)
      assert_nil   event.error
      assert_equal 1, event.saves_count
    end
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/jobs/v2/consolidate_memories_job_test.rb -n /error|retries/`
Expected: FAIL.

- [ ] **Step 3: Add error handling**

Wrap the agent call in the job:

```ruby
    def perform(chat_id:, boundary_user_count:)
      chat = Chat.find_by(id: chat_id)
      return unless chat

      existing = ConsolidationEvent.find_by(chat_id: chat.id, user_message_count: boundary_user_count)
      return if existing && existing.error.blank?
      existing&.destroy

      begin
        result = V2::ConsolidationAgent.consolidate!(chat: chat, boundary: boundary_user_count)
        ConsolidationEvent.create!(
          chat:               chat,
          user_message_count: boundary_user_count,
          saves_count:        result[:saves_count],
          updates_count:      result[:updates_count],
          deletes_count:      result[:deletes_count],
          summary_operations: result[:summary_operations]
        )
      rescue RubyLLM::Error => e
        Rails.logger.error("[V2::ConsolidateMemoriesJob] #{e.class}: #{e.message}")
        ConsolidationEvent.create!(
          chat:               chat,
          user_message_count: boundary_user_count,
          error:              e.message
        )
      end
    end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/jobs/v2/consolidate_memories_job_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/jobs/v2/consolidate_memories_job.rb test/jobs/v2/consolidate_memories_job_test.rb
git commit -m "feat(v2): ConsolidateMemoriesJob error recording"
```

---

## Task 13: `V2::ConsolidateMemoriesJob` — Turbo broadcasts

**Files:**
- Modify: `app/jobs/v2/consolidate_memories_job.rb`
- Modify: `test/jobs/v2/consolidate_memories_job_test.rb`

- [ ] **Step 1: Add failing test**

Append to `V2::ConsolidateMemoriesJobTest`:

```ruby
  test "broadcasts consolidation chip append and memories-panel replace" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "b"
      end

      appended = capture_broadcasts("chat_#{chat.id}") do
        V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
      end

      joined = appended.join("\n")
      assert_match(/turbo-stream action="append"/, joined)
      assert_match(/turbo-stream action="replace"/, joined)
      assert_match(/consolidation-chip/,           joined)
      assert_match(/memories-panel/,               joined)
    end
  end
```

Add a `capture_broadcasts` helper at the top of the class (or in test_helper). The simplest version:

```ruby
  def capture_broadcasts(stream_name)
    prior = Turbo::StreamsChannel.method(:broadcast_stream_to)
    captured = []
    Turbo::StreamsChannel.define_singleton_method(:broadcast_stream_to) do |*args, **kwargs|
      captured << kwargs[:content] if kwargs[:content]
    end
    yield
    captured
  ensure
    Turbo::StreamsChannel.define_singleton_method(:broadcast_stream_to, prior)
  end
```

**Alternative:** use `ActionCable::Channel::Base.broadcasting_for` + `ActionCable::TestHelper` if that's already set up in your Rails configuration. Mocha is also available:

```ruby
  Turbo::StreamsChannel.expects(:broadcast_append_to).once
  Turbo::StreamsChannel.expects(:broadcast_replace_to).once
  V2::ConsolidateMemoriesJob.perform_now(...)
```

Pick whichever is smaller. The mocha version is simplest — it's the one written out fully here. Replace the Step-1 test body with:

```ruby
  test "broadcasts consolidation chip append and memories-panel replace" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "b"
      end

      Turbo::StreamsChannel.expects(:broadcast_append_to).with(
        "chat_#{chat.id}", has_entries(target: "messages", partial: "v2/chats/consolidation_chip")
      ).once
      Turbo::StreamsChannel.expects(:broadcast_replace_to).with(
        "chat_#{chat.id}", has_entries(target: "memories-panel", partial: "v2/memories/panel")
      ).once

      V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
    end
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/jobs/v2/consolidate_memories_job_test.rb -n /broadcasts/`
Expected: FAIL (broadcasts not called).

- [ ] **Step 3: Add broadcasts to the happy-path branch**

Append inside the `begin` block, after `ConsolidationEvent.create!`:

```ruby
        event = ConsolidationEvent.last
        stream_name = "chat_#{chat.id}"

        Turbo::StreamsChannel.broadcast_append_to(
          stream_name,
          target:  "messages",
          partial: "v2/chats/consolidation_chip",
          locals:  { event: event }
        )
        Turbo::StreamsChannel.broadcast_replace_to(
          stream_name,
          target:  "memories-panel",
          partial: "v2/memories/panel",
          locals:  { memories: V1::MemoryStore.new.load_all }
        )
```

(Reassign `event = ConsolidationEvent.create!(...)` so the local is available; simplest pattern is `event = ConsolidationEvent.create!(...)` followed by the two broadcasts.)

Also broadcast a failure chip in the `rescue` branch:

```ruby
      rescue RubyLLM::Error => e
        Rails.logger.error("[V2::ConsolidateMemoriesJob] #{e.class}: #{e.message}")
        event = ConsolidationEvent.create!(
          chat:               chat,
          user_message_count: boundary_user_count,
          error:              e.message
        )
        Turbo::StreamsChannel.broadcast_append_to(
          "chat_#{chat.id}",
          target:  "messages",
          partial: "v2/chats/consolidation_chip",
          locals:  { event: event }
        )
      end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/jobs/v2/consolidate_memories_job_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/jobs/v2/consolidate_memories_job.rb test/jobs/v2/consolidate_memories_job_test.rb
git commit -m "feat(v2): ConsolidateMemoriesJob Turbo broadcasts (chip + panel replace)"
```

---

## Task 14: V2 routes and layout shell

**Files:**
- Modify: `config/routes.rb`
- Modify: `test/integration/routes_test.rb`
- Create: `app/views/layouts/v2.html.erb`
- Create: `app/assets/stylesheets/v2.css`
- Create: `app/controllers/v2/application_controller.rb`
- Create: `app/controllers/v2/chats_controller.rb` (stub; fleshed out in Task 15)
- Create: `app/controllers/v2/memories_controller.rb` (stub; fleshed out in Task 17)
- Create: `app/controllers/v2/messages_controller.rb` (stub; fleshed out in Task 16)

- [ ] **Step 1: Add failing route tests**

Append to `test/integration/routes_test.rb`:

```ruby
  test "v2 chats index routes" do
    assert_routing "/v2/chats", controller: "v2/chats", action: "index"
  end

  test "v2 messages nested under chats" do
    assert_routing(
      { method: "post", path: "/v2/chats/1/messages" },
      controller: "v2/messages", action: "create", chat_id: "1"
    )
  end

  test "v2 memory update route requires known type" do
    assert_routing(
      { method: "patch", path: "/v2/memories/user/role" },
      controller: "v2/memories", action: "update", type: "user", slug: "role"
    )
    assert_raises(ActionController::RoutingError) do
      Rails.application.routes.recognize_path("/v2/memories/bogus/x", method: :patch)
    end
  end

  test "root still redirects to /v1/chats (V2 is opt-in)" do
    get "/"
    assert_redirected_to "/v1/chats"
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/integration/routes_test.rb`
Expected: FAIL on V2 routing.

- [ ] **Step 3: Add the V2 namespace to routes**

Edit `config/routes.rb` — **leave the V1 block exactly as-is** and add a V2 block below it:

```ruby
Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  root to: redirect("/v1/chats")

  namespace :v1 do
    # ... existing V1 block unchanged ...
  end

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
end
```

- [ ] **Step 4: Stub controllers**

`app/controllers/v2/application_controller.rb`:

```ruby
module V2
  class ApplicationController < ::ApplicationController
    layout "v2"
  end
end
```

`app/controllers/v2/chats_controller.rb`:

```ruby
module V2
  class ChatsController < ApplicationController
    # Implemented in Task 15.
  end
end
```

`app/controllers/v2/messages_controller.rb`:

```ruby
module V2
  class MessagesController < ApplicationController
    # Implemented in Task 16.
  end
end
```

`app/controllers/v2/memories_controller.rb`:

```ruby
module V2
  class MemoriesController < ApplicationController
    # Implemented in Task 17.
  end
end
```

- [ ] **Step 5: Layout**

`app/views/layouts/v2.html.erb`:

```erb
<!DOCTYPE html>
<html>
  <head>
    <title>Memory Bank · V2</title>
    <%= csrf_meta_tags %>
    <%= csp_meta_tag %>
    <%= stylesheet_link_tag "v1", "data-turbo-track": "reload" %>
    <%= stylesheet_link_tag "v2", "data-turbo-track": "reload" %>
    <%= javascript_importmap_tags %>
  </head>
  <body>
    <main class="v1-app">
      <%= yield %>
    </main>
  </body>
</html>
```

Note: the layout keeps the `.v1-app` body class so the existing V1 stylesheet rules apply. V2's stylesheet is an additive delta loaded after V1's.

- [ ] **Step 6: Stylesheet delta**

`app/assets/stylesheets/v2.css`:

```css
.v1-app .consolidation-chip {
  align-self: center;
  max-width: 70ch;
  margin: 0.5rem 0;
  padding: 0.25rem 0.75rem;
  font-size: 0.8rem;
  color: #6b7280;
  background: transparent;
  border-top: 1px dashed #e5e7eb;
  border-bottom: 1px dashed #e5e7eb;
  text-align: center;
  border-radius: 0;
}
.v1-app .consolidation-chip.error {
  color: #b91c1c;
  border-color: #fecaca;
}
```

- [ ] **Step 7: Run route tests**

Run: `bin/rails test test/integration/routes_test.rb`
Expected: PASS.

- [ ] **Step 8: Commit**

```bash
git add config/routes.rb test/integration/routes_test.rb \
        app/controllers/v2/ app/views/layouts/v2.html.erb app/assets/stylesheets/v2.css
git commit -m "feat(v2): routes, layout, stylesheet, controller stubs"
```

---

## Task 15: `V2::ChatsController` + views

**Files:**
- Modify: `app/controllers/v2/chats_controller.rb`
- Create: `app/views/v2/chats/index.html.erb`
- Create: `app/views/v2/chats/show.html.erb`
- Create: `app/views/v2/chats/_sidebar.html.erb`
- Create: `app/views/v2/chats/_message.html.erb`
- Create: `app/views/v2/chats/_tool_call_chip.html.erb`
- Create: `app/views/v2/chats/_consolidation_chip.html.erb`
- Create: `app/views/v2/chats/_composer.html.erb`
- Create: `test/controllers/v2/chats_controller_test.rb`

Mostly a copy of V1 with two differences: `Chat.where(version: "v2")` filter, and `#show` builds a merged `@timeline` of messages + consolidation events.

- [ ] **Step 1: Write failing tests**

`test/controllers/v2/chats_controller_test.rb`:

```ruby
require "test_helper"

class V2::ChatsControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper

  test "index lists only v2 chats" do
    with_tmp_memory_root do
      v2 = Chat.create!(version: "v2", title: "Hello V2")
      Chat.create!(version: "v1", title: "V1 chat")
      get "/v2/chats"
      assert_response :success
      assert_select "a", text: /Hello V2/
      assert_select "a", text: /V1 chat/, count: 0
    end
  end

  test "create builds a v2 chat and redirects" do
    with_tmp_memory_root do
      assert_difference -> { Chat.where(version: "v2").count } do
        post "/v2/chats"
      end
      assert_redirected_to "/v2/chats/#{Chat.last.id}"
      assert_equal "v2", Chat.last.version
    end
  end

  test "show renders messages + consolidation events interleaved" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2", title: "Hi")
      chat.messages.create!(role: "user",      content: "first")
      ConsolidationEvent.create!(chat: chat, user_message_count: 15, saves_count: 1)
      chat.messages.create!(role: "assistant", content: "reply")

      get "/v2/chats/#{chat.id}"
      assert_response :success
      assert_match "consolidation-chip", response.body
    end
  end

  test "destroy removes the chat" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2", title: "Hi")
      assert_difference -> { Chat.count }, -1 do
        delete "/v2/chats/#{chat.id}"
      end
      assert_redirected_to "/v2/chats"
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/controllers/v2/chats_controller_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement the controller**

`app/controllers/v2/chats_controller.rb`:

```ruby
module V2
  class ChatsController < ApplicationController
    before_action :set_chat, only: %i[show destroy]

    def index
      @chats = Chat.where(version: "v2").order(updated_at: :desc)
    end

    def show
      @chats    = Chat.where(version: "v2").order(updated_at: :desc)
      @messages = @chat.messages.order(:created_at)
      @events   = @chat.consolidation_events.order(:created_at)
      @timeline = (@messages.to_a + @events.to_a).sort_by(&:created_at)
      @memories = V1::MemoryStore.new.load_all
    end

    def create
      chat = V2::ChatAgent.create!(version: "v2")
      redirect_to v2_chat_path(chat)
    end

    def destroy
      @chat.destroy
      redirect_to v2_chats_path
    end

    private

    def set_chat
      @chat = Chat.where(version: "v2").find(params[:id])
    end
  end
end
```

- [ ] **Step 4: Views (copy of V1 with V2 paths + consolidation chip dispatch)**

`app/views/v2/chats/index.html.erb`:

```erb
<section class="chats-list">
  <%= render "sidebar", chats: @chats, current_chat: nil %>
  <%= button_to "New chat", v2_chats_path, method: :post %>
</section>
<section class="chat-thread empty-state">
  <p>Pick a chat or start a new one.</p>
</section>
<aside class="memories-panel" id="memories-panel">
  <em>No chat selected.</em>
</aside>
```

`app/views/v2/chats/_sidebar.html.erb`:

```erb
<nav aria-label="Chats">
  <% chats.each do |chat| %>
    <%= link_to (chat.title.presence || "Untitled"), v2_chat_path(chat),
        class: ("active" if current_chat&.id == chat.id) %>
  <% end %>
</nav>
```

`app/views/v2/chats/show.html.erb`:

```erb
<section class="chats-list">
  <%= render "sidebar", chats: @chats, current_chat: @chat %>
  <%= button_to "New chat", v2_chats_path, method: :post %>
</section>

<section class="chat-thread" id="chat-thread">
  <%= turbo_stream_from "chat_#{@chat.id}" %>
  <div id="messages">
    <% @timeline.each do |item| %>
      <% case item
         when Message %>
           <%= render "v2/chats/message", message: item %>
         <% when ConsolidationEvent %>
           <%= render "v2/chats/consolidation_chip", event: item %>
      <% end %>
    <% end %>
  </div>
  <%= render "composer", chat: @chat %>
</section>

<aside class="memories-panel" id="memories-panel">
  <%= render "v2/memories/panel", memories: @memories %>
</aside>
```

`app/views/v2/chats/_message.html.erb`:

```erb
<div class="message <%= message.role %>" id="<%= dom_id(message) %>">
  <p><%= simple_format(message.content) %></p>
  <% message.tool_calls.each do |tc| %>
    <%= render "v2/chats/tool_call_chip", tool_call: tc %>
  <% end %>
</div>
```

`app/views/v2/chats/_tool_call_chip.html.erb`:

```erb
<span class="tool-call-chip">
  <%= tool_call.name %>
  <% if tool_call.arguments["type"] && tool_call.arguments["slug"] %>
    → <%= tool_call.arguments["type"] %>/<%= tool_call.arguments["slug"] %>
  <% end %>
</span>
```

`app/views/v2/chats/_consolidation_chip.html.erb`:

```erb
<div class="consolidation-chip<%= " error" if event.error %>"
     id="<%= dom_id(event) %>"
     title="<%= event.summary_operations.map { |o| "#{o['op']} #{o['type']}/#{o['slug']}" }.join("\n") %>">
  <% if event.error %>
    — Memory consolidation failed at message <%= event.user_message_count %> —
  <% else %>
    — Memory consolidated at message <%= event.user_message_count %> —
    <%= event.saves_count %> added · <%= event.updates_count %> updated · <%= event.deletes_count %> removed
  <% end %>
</div>
```

`app/views/v2/chats/_composer.html.erb`:

```erb
<%= form_with url: v2_chat_messages_path(chat), method: :post,
              data: { controller: "chat-form" }, class: "composer" do |f| %>
  <%= f.text_area :content, placeholder: "Message", rows: 2,
                  data: { "chat-form-target": "textarea" } %>
  <%= f.submit "Send" %>
<% end %>
```

- [ ] **Step 5: Create a stub memories panel partial so Step 4's `show.html.erb` doesn't 500 before Task 17 lands**

`app/views/v2/memories/_panel.html.erb`:

```erb
<section id="memories-panel">
  <% V1::MemoryStore::TYPES.each do |type| %>
    <details open>
      <summary><strong><%= type.to_s.capitalize %></strong></summary>
      <% Array(memories[type]).each do |entry| %>
        <article class="memory-entry" data-type="<%= type %>" data-slug="<%= entry.slug %>">
          <strong><%= entry.slug %></strong>
          <p><%= entry.description %></p>
        </article>
      <% end %>
    </details>
  <% end %>
</section>
```

- [ ] **Step 6: Run tests**

Run: `bin/rails test test/controllers/v2/chats_controller_test.rb`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add app/controllers/v2/chats_controller.rb app/views/v2/ test/controllers/v2/chats_controller_test.rb
git commit -m "feat(v2): ChatsController + views with merged message/event timeline"
```

---

## Task 16: `V2::MessagesController` + enqueue on boundary

**Files:**
- Modify: `app/controllers/v2/messages_controller.rb`
- Create: `app/views/v2/messages/create.turbo_stream.erb`
- Create: `app/views/v2/messages/error.turbo_stream.erb`
- Create: `test/controllers/v2/messages_controller_test.rb`

- [ ] **Step 1: Write failing tests**

`test/controllers/v2/messages_controller_test.rb`:

```ruby
require "test_helper"

class V2::MessagesControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper
  include ActiveJob::TestHelper

  setup { @chat = Chat.create!(version: "v2") }

  teardown { RubyLLMStub.reset!(V2::ChatAgent) }

  test "create persists user message and renders turbo stream" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }

      post "/v2/chats/#{@chat.id}/messages",
           params: { content: "hello" },
           as: :turbo_stream

      assert_response :success
      assert_match 'turbo-stream action="append"', response.body
    end
  end

  test "does not enqueue ConsolidateMemoriesJob before the 15th user message" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }

      assert_no_enqueued_jobs(only: V2::ConsolidateMemoriesJob) do
        14.times do |i|
          post "/v2/chats/#{@chat.id}/messages",
               params: { content: "msg #{i}" }, as: :turbo_stream
        end
      end
    end
  end

  test "enqueues ConsolidateMemoriesJob on the 15th user message with correct args" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }

      14.times do |i|
        post "/v2/chats/#{@chat.id}/messages",
             params: { content: "msg #{i}" }, as: :turbo_stream
      end

      assert_enqueued_with(
        job:  V2::ConsolidateMemoriesJob,
        args: [{chat_id: @chat.id, boundary_user_count: 15}]
      ) do
        post "/v2/chats/#{@chat.id}/messages",
             params: { content: "message 15" }, as: :turbo_stream
      end
    end
  end

  test "enqueues again at the 30th user message" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }

      15.times { post "/v2/chats/#{@chat.id}/messages", params: { content: "m" }, as: :turbo_stream }

      14.times { post "/v2/chats/#{@chat.id}/messages", params: { content: "m" }, as: :turbo_stream }

      assert_enqueued_with(
        job:  V2::ConsolidateMemoriesJob,
        args: [{chat_id: @chat.id, boundary_user_count: 30}]
      ) do
        post "/v2/chats/#{@chat.id}/messages", params: { content: "m" }, as: :turbo_stream
      end
    end
  end
end
```

Note: `assert_enqueued_with`'s `args` format is Rails 8 — kwargs are passed as a single hash in the first array slot. Adjust if your Rails version serializes differently.

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/controllers/v2/messages_controller_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement the controller**

`app/controllers/v2/messages_controller.rb`:

```ruby
module V2
  class MessagesController < ApplicationController
    CONSOLIDATION_EVERY_N_USER_MESSAGES = 15

    def create
      @chat = Chat.where(version: "v2").find(params[:chat_id])
      content = params.require(:content)

      assign_title_if_blank(content)

      V2::ChatAgent.find(@chat.id).ask(content)

      ordered            = @chat.messages.order(:created_at)
      @assistant_message = ordered.where(role: "assistant").last
      @user_message      = ordered.where(role: "user").last
      @memories          = V1::MemoryStore.new.load_all

      maybe_enqueue_consolidation

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v2_chat_path(@chat) }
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

      V2::ConsolidateMemoriesJob.perform_later(
        chat_id: @chat.id,
        boundary_user_count: user_count
      )
    end
  end
end
```

- [ ] **Step 4: Turbo templates**

`app/views/v2/messages/create.turbo_stream.erb`:

```erb
<%= turbo_stream.append "messages" do %>
  <%= render "v2/chats/message", message: @user_message %>
<% end %>
<%= turbo_stream.append "messages" do %>
  <%= render "v2/chats/message", message: @assistant_message %>
<% end %>
<%= turbo_stream.replace "memories-panel" do %>
  <%= render "v2/memories/panel", memories: @memories %>
<% end %>
```

`app/views/v2/messages/error.turbo_stream.erb`:

```erb
<%= turbo_stream.append "messages" do %>
  <div class="message assistant error">
    <p>Gemini request failed: <%= @error %>.</p>
  </div>
<% end %>
```

- [ ] **Step 5: Run tests**

Run: `bin/rails test test/controllers/v2/messages_controller_test.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/controllers/v2/messages_controller.rb app/views/v2/messages/ test/controllers/v2/messages_controller_test.rb
git commit -m "feat(v2): MessagesController with consolidation enqueue on 15-msg boundary"
```

---

## Task 17: `V2::MemoriesController` + full panel/entry/drawer views

**Files:**
- Modify: `app/controllers/v2/memories_controller.rb`
- Modify: `app/views/v2/memories/_panel.html.erb` (expand the stub from Task 15)
- Create: `app/views/v2/memories/index.html.erb`
- Create: `app/views/v2/memories/_entry.html.erb`
- Create: `app/views/v2/memories/_drawer.html.erb`
- Create: `app/views/v2/memories/create.turbo_stream.erb`
- Create: `app/views/v2/memories/update.turbo_stream.erb`
- Create: `app/views/v2/memories/destroy.turbo_stream.erb`
- Create: `test/controllers/v2/memories_controller_test.rb`

Manual memory CRUD goes through `V2::Tools::SaveMemory` so the length cap, whitespace normalization, and similarity short-circuit apply to UI edits as well. Delete uses `V2::Tools::DeleteMemory`.

- [ ] **Step 1: Write failing tests**

`test/controllers/v2/memories_controller_test.rb`:

```ruby
require "test_helper"

class V2::MemoriesControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper

  test "index renders all memories" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "r", body: "b")
      get "/v2/memories"
      assert_response :success
      assert_match "role", response.body
    end
  end

  test "create upserts a new entry through V2 tool (with body cap)" do
    with_tmp_memory_root do
      post "/v2/memories",
           params: { type: "user", slug: "role", description: "d", body: "b" },
           as: :turbo_stream
      assert_response :success
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
    end
  end

  test "create rejects body over 500 chars" do
    with_tmp_memory_root do
      post "/v2/memories",
           params: { type: "user", slug: "role", description: "d", body: "x" * 501 },
           as: :turbo_stream
      assert_response :unprocessable_entity
    end
  end

  test "update modifies an entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "old", body: "old")
      patch "/v2/memories/user/role",
            params: { description: "new", body: "new body" },
            as: :turbo_stream
      assert_response :success
      assert_equal "new body", V1::MemoryStore.new.find(:user, "role").body.strip
    end
  end

  test "destroy removes an entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "d", body: "b")
      delete "/v2/memories/user/role", as: :turbo_stream
      assert_response :success
      assert_nil V1::MemoryStore.new.find(:user, "role")
    end
  end

  test "destroy returns 404 for unknown slug" do
    with_tmp_memory_root do
      delete "/v2/memories/user/ghost", as: :turbo_stream
      assert_response :not_found
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/controllers/v2/memories_controller_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement the controller**

`app/controllers/v2/memories_controller.rb`:

```ruby
module V2
  class MemoriesController < ApplicationController
    before_action :resolve_type, only: %i[update destroy create]

    def index
      @memories = V1::MemoryStore.new.load_all
    end

    def create
      result = V2::Tools::SaveMemory.new.execute(
        type: params.require(:type),
        slug: params.require(:slug),
        description: params.require(:description),
        body: params.require(:body)
      )
      if result[:ok]
        @memories = V1::MemoryStore.new.load_all
        respond_to do |format|
          format.turbo_stream
          format.html { redirect_to v2_memories_path }
        end
      else
        render plain: result[:error], status: :unprocessable_entity
      end
    end

    def update
      result = V2::Tools::SaveMemory.new.execute(
        type: @type.to_s, slug: params[:slug],
        description: params.require(:description),
        body: params.require(:body)
      )
      if result[:ok]
        @memories = V1::MemoryStore.new.load_all
        respond_to do |format|
          format.turbo_stream
          format.html { redirect_to v2_memories_path }
        end
      else
        render plain: result[:error], status: :unprocessable_entity
      end
    end

    def destroy
      result = V2::Tools::DeleteMemory.new.execute(type: @type.to_s, slug: params[:slug])
      return head :not_found if !result[:ok] && result[:error] == "not_found"
      @memories = V1::MemoryStore.new.load_all
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v2_memories_path }
      end
    end

    private

    def resolve_type
      type = (params[:type] || params.dig(:memory, :type)).to_s.to_sym
      head :bad_request and return unless V1::MemoryStore::TYPES.include?(type)
      @type = type
    end
  end
end
```

- [ ] **Step 4: Full panel view (replace the stub from Task 15)**

`app/views/v2/memories/_panel.html.erb`:

```erb
<section id="memories-panel" data-controller="memory-drawer">
  <% V1::MemoryStore::TYPES.each do |type| %>
    <details open>
      <summary><strong><%= type.to_s.capitalize %></strong></summary>
      <% Array(memories[type]).each do |entry| %>
        <%= render "v2/memories/entry", type: type, entry: entry %>
      <% end %>
      <%= render "v2/memories/drawer", type: type, entry: nil %>
      <button type="button" data-action="memory-drawer#openNew" data-type="<%= type %>">+ New</button>
    </details>
  <% end %>
</section>
```

- [ ] **Step 5: Entry, drawer, index, and Turbo response templates**

`app/views/v2/memories/index.html.erb`:

```erb
<section class="chats-list"><em>Memories</em></section>
<section class="chat-thread">
  <%= render "v2/memories/panel", memories: @memories %>
</section>
<aside class="memories-panel"></aside>
```

`app/views/v2/memories/_entry.html.erb`:

```erb
<article class="memory-entry" data-action="click->memory-drawer#open"
         data-type="<%= type %>" data-slug="<%= entry.slug %>"
         data-description="<%= entry.description %>" data-body="<%= entry.body %>">
  <strong><%= entry.slug %></strong>
  <p><%= entry.description %></p>
</article>
```

`app/views/v2/memories/_drawer.html.erb`:

```erb
<aside class="drawer" hidden data-memory-drawer-target="drawer">
  <%= form_with url: v2_memories_path, method: :post, data: { memory_drawer_target: "form" } do |f| %>
    <%= f.hidden_field :type, data: { memory_drawer_target: "typeField" } %>
    <%= f.label :slug %><%= f.text_field :slug, data: { memory_drawer_target: "slugField" } %>
    <%= f.label :description %><%= f.text_field :description, data: { memory_drawer_target: "descField" } %>
    <%= f.label :body %><%= f.text_area :body, data: { memory_drawer_target: "bodyField" }, maxlength: 500 %>
    <%= f.submit "Save" %>
    <button type="button" data-action="memory-drawer#close">Cancel</button>
    <button type="button" data-action="memory-drawer#deleteEntry">Delete</button>
  <% end %>
</aside>
```

`app/views/v2/memories/create.turbo_stream.erb`, `update.turbo_stream.erb`, `destroy.turbo_stream.erb` (identical bodies):

```erb
<%= turbo_stream.replace "memories-panel" do %>
  <%= render "v2/memories/panel", memories: @memories %>
<% end %>
```

- [ ] **Step 6: Run tests**

Run: `bin/rails test test/controllers/v2/memories_controller_test.rb`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add app/controllers/v2/memories_controller.rb app/views/v2/memories/ test/controllers/v2/memories_controller_test.rb
git commit -m "feat(v2): MemoriesController + full panel/entry/drawer views"
```

---

## Task 18: Update memory drawer Stimulus controller for V2 URLs

**Files:**
- Modify: `app/javascript/controllers/memory_drawer_controller.js`

The V1 Stimulus controller hard-codes `/v1/memories/...` URLs. For V2 we either duplicate the controller under a new `data-controller="memory-drawer-v2"` or make the existing controller version-aware. Simpler: accept the base URL from a data attribute on the panel and let both V1 and V2 reuse the same Stimulus class.

- [ ] **Step 1: Add a `baseUrl` value to the controller**

Edit `app/javascript/controllers/memory_drawer_controller.js`:

```javascript
import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["drawer", "form", "typeField", "slugField", "descField", "bodyField"]
  static values  = { baseUrl: { type: String, default: "/v1/memories" } }

  open(event) {
    const el = event.currentTarget
    this.fill({
      type: el.dataset.type,
      slug: el.dataset.slug,
      description: el.dataset.description,
      body: el.dataset.body,
      editing: true,
    })
  }

  openNew(event) {
    this.fill({
      type: event.currentTarget.dataset.type,
      slug: "",
      description: "",
      body: "",
      editing: false,
    })
  }

  close() {
    this.drawerTarget.hidden = true
  }

  deleteEntry() {
    if (!this.slugFieldTarget.value) return
    const url = `${this.baseUrlValue}/${this.typeFieldTarget.value}/${this.slugFieldTarget.value}`
    fetch(url, {
      method: "DELETE",
      headers: { "X-CSRF-Token": document.querySelector("meta[name=csrf-token]").content,
                 Accept: "text/vnd.turbo-stream.html" },
    }).then(r => r.text()).then(Turbo.renderStreamMessage)
    this.close()
  }

  fill({ type, slug, description, body, editing }) {
    this.typeFieldTarget.value = type
    this.slugFieldTarget.value = slug
    this.slugFieldTarget.readOnly = editing
    this.descFieldTarget.value = description
    this.bodyFieldTarget.value = body
    if (editing) {
      this.formTarget.action = `${this.baseUrlValue}/${type}/${slug}`
      this.formTarget.querySelector('input[name=_method]')?.remove()
      const methodInput = document.createElement("input")
      methodInput.type = "hidden"; methodInput.name = "_method"; methodInput.value = "patch"
      this.formTarget.prepend(methodInput)
    } else {
      this.formTarget.action = this.baseUrlValue
      this.formTarget.querySelector('input[name=_method]')?.remove()
    }
    this.drawerTarget.hidden = false
  }
}
```

The default value `"/v1/memories"` preserves V1 behavior without requiring changes to V1 templates. V2's panel declares the override below.

- [ ] **Step 2: Override `baseUrl` in V2's panel partial**

Edit `app/views/v2/memories/_panel.html.erb`:

```erb
<section id="memories-panel"
         data-controller="memory-drawer"
         data-memory-drawer-base-url-value="/v2/memories">
  <% V1::MemoryStore::TYPES.each do |type| %>
    ...
```

- [ ] **Step 3: Smoke-check in a browser**

Run: `bin/rails server`, open `/v2/chats`, start a new chat, open the memories panel, click "+ New" under User, confirm the drawer opens and the form's `action` is `/v2/memories`. (This step is manual — no automated test asserts JS behaviour in V2's test suite.)

- [ ] **Step 4: Verify V1 still works**

Visit `/v1/chats`, confirm the V1 memories panel still opens the drawer and submits to `/v1/memories`.

- [ ] **Step 5: Commit**

```bash
git add app/javascript/controllers/memory_drawer_controller.js app/views/v2/memories/_panel.html.erb
git commit -m "feat(v2): Stimulus memory-drawer accepts baseUrl; V2 panel sets /v2/memories"
```

---

## Task 19: Golden-path system test

**Files:**
- Create: `test/system/v2/chat_flow_test.rb`

- [ ] **Step 1: Write the test**

`test/system/v2/chat_flow_test.rb`:

```ruby
require "application_system_test_case"

class V2::ChatFlowTest < ApplicationSystemTestCase
  include MemoryStoreHelper
  include ActiveJob::TestHelper

  teardown do
    RubyLLMStub.reset!(V2::ChatAgent)
    RubyLLMStub.reset_consolidation!(V2::ConsolidationAgent)
  end

  test "fifteenth user message triggers consolidation and renders the chip" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }
      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "Senior Ruby engineer"
      end

      visit "/v2/chats"
      click_button "New chat"

      # Send 14 user messages — no consolidation yet.
      14.times do |i|
        fill_in "content", with: "message #{i}"
        click_button "Send"
      end
      refute_selector ".consolidation-chip"

      # Perform the enqueued job synchronously so rack_test can assert on the DOM.
      perform_enqueued_jobs do
        fill_in "content", with: "message 15"
        click_button "Send"
      end

      # The chip doesn't arrive via an actual Action Cable pipe under rack_test,
      # but the ConsolidationEvent row was created — reloading the page renders it
      # through ChatsController#show's @timeline.
      visit current_url
      assert_selector ".consolidation-chip", text: "Memory consolidated at message 15"
      assert_selector ".memory-entry",       text: "role"
    end
  end
end
```

Note: rack_test doesn't connect to Action Cable, so the live broadcast isn't observable here — we assert on persisted state + re-render instead. Still exercises the full chain: controller → job → agent → tools → store → `ConsolidationEvent` → view.

- [ ] **Step 2: Run**

Run: `bin/rails test:system`
Expected: PASS.

- [ ] **Step 3: Commit**

```bash
git add test/system/v2/chat_flow_test.rb
git commit -m "test(v2): golden-path system test for consolidation chip"
```

---

## Task 20: Full test run + tag `v2.0.0`

- [ ] **Step 1: Full suite**

Run: `bin/rails test && bin/rails test:system`
Expected: all green. Should see V1 (49 tests) and V2 (new count) both passing.

- [ ] **Step 2: Manual smoke (optional; requires real Gemini key)**

1. `bin/rails server` with `gemini.api_key` configured.
2. Visit `http://localhost:3000/v2/chats`. Start a new chat.
3. Send 15 messages (any content) and wait. After the 15th, a consolidation chip should appear in the thread (after the background job completes — watch `bin/jobs` output).
4. Check the memories panel updates.
5. Visit `/v1/chats` and confirm existing V1 chats are untouched.

- [ ] **Step 3: Tag**

```bash
git tag v2.0.0 -m "Memory Bank V2"
```

---

## Self-review

**Spec coverage:**

| Spec section | Covered by task |
|---|---|
| §1 Purpose | Tasks 3–5 (structural compression), Tasks 8–13 (consolidation) |
| §2 Non-goals | No-op — nothing builds the excluded features |
| §3 Relationship to V1 | Task 14 Step 3 (leaves V1 block alone); Tasks 15, 17, 18 reuse V1 assets and layout |
| §4 High-level architecture | Tasks 3–13 implement the four new components |
| §5 Memory taxonomy / file layout | Reuses V1::MemoryStore — no task needed; validated by existing V1 tests |
| §6.1 `consolidation_events` table | Task 1 |
| §6.2 No other schema changes | Task 1 self-contained |
| §7.1 `V2::Tools::SaveMemory` rules | Tasks 3 (length cap), 4 (whitespace), 5 (similarity) |
| §7.2 `V2::Tools::DeleteMemory` | Task 6 |
| §7.3 Accounting rules | Tasks 9 (`aggregate`) + 10 (`RubyLLMStub.aggregate` mirror), validated in Tasks 11–13 |
| §7.4 `V2::ChatAgent` | Task 7 |
| §7.5 `V2::ConsolidationAgent` | Tasks 8, 9 |
| §7.6 `V2::ConsolidateMemoriesJob` | Tasks 11 (happy/idempotent), 12 (error), 13 (broadcasts) |
| §7.7 `V2::MessagesController` enqueue | Task 16 |
| §7.8 `V2::ChatsController`, `V2::MemoriesController` | Tasks 15, 17 |
| §8 Routes | Task 14 |
| §9.1 Merged timeline | Task 15 (`#show` builds `@timeline`) |
| §9.2 Chip partial | Task 15 Step 4 (`_consolidation_chip.html.erb`) |
| §9.3 Live update | Task 13 (broadcasts) + Task 15 (`turbo_stream_from`) |
| §10.1 LLM failure | Task 12 (records error) + Task 13 (failure chip broadcast) |
| §10.2 Tool failure | Inherited from V1 tool shape + V2 compression rules; tested in Tasks 3–6 |
| §10.3 Chat-agent inline save | Same as §10.2 |
| §10.4 Job enqueue race | Task 16 (enqueue after `ask`); Turbo stream connected in Task 15 show.html.erb |
| §10.5 Chat deletion | Task 1 (`dependent: :destroy` via Task 2) + Task 11 (`find_by(id:)` null check) |
| §11 Testing | Tasks 1, 3–17, 19 |
| §12 Configuration | No task needed — no new config |

No gaps.

**Placeholder scan:** No "TBD"/"TODO"/"later". Two spots flag implementation-level adaptation:
- Task 9 Step 3 notes that `tool_call.result_payload` may differ in RubyLLM 1.14 — the contract the job consumes (Hash with four keys) stays fixed.
- Task 13 Step 1 offers two alternative test implementations (custom capture helper vs mocha `.expects`), recommending mocha for size. The chosen implementation is written out fully.

**Type / name consistency check:**
- `ConsolidationEvent` attributes (`chat_id`, `user_message_count`, `saves_count`, `updates_count`, `deletes_count`, `summary_operations`, `error`) used consistently across Tasks 1, 11, 12, 13, 15.
- `V2::ConsolidationAgent.consolidate!(chat:, boundary:)` signature consistent across Tasks 9, 10, 11, 12.
- `V2::ConsolidateMemoriesJob.perform(chat_id:, boundary_user_count:)` consistent across Tasks 11, 12, 13, 16, 19.
- Tool return shapes (`{ok: true, …, skipped?: true}` / `{ok: false, error: …}`) match §7.1–§7.3 of the spec.
- Summary operations JSON shape (`{op:, type:, slug:}`) consistent between Tasks 9 (`aggregate`) and 15 (chip tooltip: `event.summary_operations.map { |o| "#{o['op']} ..." }` — note string keys, since JSON columns deserialize to string-keyed hashes).
