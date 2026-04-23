# Memory Bank V3 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship V3 — DB-backed memory storage with row-level provenance (`created_by_*` / `last_updated_by_*` FKs to `chats` / `messages`). V3 carries V2's inline structural compression (length cap, whitespace normalization, Jaccard similarity short-circuit) and periodic consolidation every 15 user messages. V3 is **additive**: V1 and V2 remain untouched and keep writing to `storage/memory/*.md`.

**Architecture:** One `memories` table, one `Memory` AR model. A new `V3::MemoryStore` is a DB-backed replacement for `V1::MemoryStore` with the same conceptual API, plus a `provenance:` kwarg on `upsert`. `V3::Tools::SaveMemory` / `V3::Tools::DeleteMemory` take a `provenance:` lambda resolved at execute time; `V3::ChatAgent` wires tools to point at the current chat's latest user message; `V3::ConsolidationAgent` binds provenance to the boundary message. `V3::ConsolidateMemoriesJob` reuses the V2 `ConsolidationEvent` model. Controllers and views mirror V1 patterns (V2's UI isn't implemented yet), namespaced under `V3::` / `v3/`.

**Tech Stack:** Ruby 4.0.1, Rails 8.1.3, SQLite + Solid Queue, RubyLLM 1.14.1, Gemini 2.5 Flash, Hotwire (Turbo + Stimulus), Propshaft, Minitest.

**Spec:** `docs/superpowers/specs/2026-04-22-memory-bank-v3-design.md`

**Implementation guidance:**
- Tests first. Every task that adds behavior has a failing test before implementation.
- Commit at the end of every task. Keep commits small and self-describing.
- Gemini is never called in tests — extend the `RubyLLMStub` in Task 8 for V3 agents.
- Do not modify anything under `app/.../v1/`, `app/.../v2/`, `test/.../v1/`, `test/.../v2/`, or the V1/V2 route blocks in `config/routes.rb`. V1 and V2 are frozen.
- V1 and V2 are both good templates for UI partials — the three-column layout, `turbo_stream_from dom_id(@chat)` pattern, and timeline merging are established in both. The V3 view partials below are near-copies of V2's where the shape overlaps.

---

## Task 1: Migration and `Memory` AR model

**Files:**
- Create: `db/migrate/YYYYMMDDHHMMSS_create_memories.rb`
- Create: `app/models/memory.rb`
- Create: `test/models/memory_test.rb`

- [ ] **Step 1: Write the failing test**

`test/models/memory_test.rb`:

```ruby
require "test_helper"

class MemoryTest < ActiveSupport::TestCase
  test "requires type_tag, slug, description, body" do
    memory = Memory.new
    refute memory.valid?
    %i[type_tag slug description body].each do |attr|
      assert_includes memory.errors.attribute_names, attr
    end
  end

  test "rejects unknown type_tag" do
    memory = Memory.new(type_tag: "nope", slug: "s", description: "d", body: "b")
    refute memory.valid?
    assert_includes memory.errors.attribute_names, :type_tag
  end

  test "accepts the four known type_tags" do
    %w[user feedback project reference].each do |type|
      memory = Memory.new(type_tag: type, slug: "slug-#{type}", description: "d", body: "b")
      assert memory.valid?, "expected #{type} to be valid: #{memory.errors.full_messages}"
    end
  end

  test "slug must be unique within a type_tag" do
    Memory.create!(type_tag: "user", slug: "role", description: "d", body: "b")
    dup = Memory.new(type_tag: "user", slug: "role", description: "d", body: "b")
    refute dup.valid?
    assert_includes dup.errors.attribute_names, :slug
  end

  test "slug can repeat across different type_tags" do
    Memory.create!(type_tag: "user", slug: "role", description: "d", body: "b")
    other = Memory.new(type_tag: "project", slug: "role", description: "d", body: "b")
    assert other.valid?
  end

  test "slug length is capped at 64" do
    memory = Memory.new(type_tag: "user", slug: "x" * 65, description: "d", body: "b")
    refute memory.valid?
    assert_includes memory.errors.attribute_names, :slug
  end

  test "description length is capped at 140" do
    memory = Memory.new(type_tag: "user", slug: "s", description: "d" * 141, body: "b")
    refute memory.valid?
    assert_includes memory.errors.attribute_names, :description
  end

  test "provenance FKs are optional" do
    memory = Memory.new(type_tag: "user", slug: "s", description: "d", body: "b")
    assert memory.valid?
    assert_nil memory.created_by_chat_id
    assert_nil memory.last_updated_by_chat_id
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/models/memory_test.rb`
Expected: FAIL (`uninitialized constant Memory`).

- [ ] **Step 3: Generate the migration**

Run: `bin/rails generate migration CreateMemories`

Replace the generated file's body with:

```ruby
class CreateMemories < ActiveRecord::Migration[8.1]
  def change
    create_table :memories do |t|
      t.string  :type_tag,    null: false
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

- [ ] **Step 4: Run migration**

Run: `bin/rails db:migrate db:test:prepare`
Expected: schema updated with new `memories` table.

- [ ] **Step 5: Write the model**

`app/models/memory.rb`:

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

- [ ] **Step 6: Run and confirm pass**

Run: `bin/rails test test/models/memory_test.rb`
Expected: PASS (8 tests).

- [ ] **Step 7: Commit**

```bash
git add db/migrate app/models/memory.rb test/models/memory_test.rb db/schema.rb
git commit -m "feat(v3): memories table + Memory model with validations"
```

---

## Task 2: Cascade provenance FKs on chat/message deletion

**Files:**
- Modify: `app/models/chat.rb`
- Modify: `app/models/message.rb`
- Modify: `test/models/memory_test.rb` (add cascade tests)

- [ ] **Step 1: Add the failing tests**

Append to `test/models/memory_test.rb`:

```ruby
  test "chat deletion nullifies created_by_chat_id" do
    chat = Chat.create!(version: "v3")
    memory = Memory.create!(type_tag: "user", slug: "s", description: "d", body: "b",
                            created_by_chat: chat, last_updated_by_chat: chat)
    chat.destroy
    memory.reload
    assert_nil memory.created_by_chat_id
    assert_nil memory.last_updated_by_chat_id
  end

  test "message deletion nullifies created_by_message_id" do
    chat    = Chat.create!(version: "v3")
    message = chat.messages.create!(role: "user", content: "hi")
    memory  = Memory.create!(type_tag: "user", slug: "s", description: "d", body: "b",
                             created_by_message: message, last_updated_by_message: message)
    message.destroy
    memory.reload
    assert_nil memory.created_by_message_id
    assert_nil memory.last_updated_by_message_id
  end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/models/memory_test.rb -n /nullifies/`
Expected: FAIL (association does not exist on Chat/Message; cascade does not fire).

- [ ] **Step 3: Add `has_many` with `dependent: :nullify` on `Chat`**

`app/models/chat.rb`:

```ruby
class Chat < ApplicationRecord
  acts_as_chat
  has_many :consolidation_events, dependent: :destroy

  has_many :created_memories,      class_name: "Memory", foreign_key: "created_by_chat_id",      dependent: :nullify
  has_many :last_updated_memories, class_name: "Memory", foreign_key: "last_updated_by_chat_id", dependent: :nullify
end
```

- [ ] **Step 4: Add `has_many` with `dependent: :nullify` on `Message`**

`app/models/message.rb`:

```ruby
class Message < ApplicationRecord
  acts_as_message
  has_many_attached :attachments

  has_many :created_memories,      class_name: "Memory", foreign_key: "created_by_message_id",      dependent: :nullify
  has_many :last_updated_memories, class_name: "Memory", foreign_key: "last_updated_by_message_id", dependent: :nullify
end
```

- [ ] **Step 5: Run and confirm pass**

Run: `bin/rails test test/models/memory_test.rb`
Expected: PASS (all tests).

- [ ] **Step 6: Commit**

```bash
git add app/models/chat.rb app/models/message.rb test/models/memory_test.rb
git commit -m "feat(v3): nullify memory provenance FKs on chat/message destroy"
```

---

## Task 3: `V3::MemoryStore`

**Files:**
- Create: `app/services/v3/memory_store.rb`
- Create: `test/services/v3/memory_store_test.rb`

- [ ] **Step 1: Write the failing test**

`test/services/v3/memory_store_test.rb`:

```ruby
require "test_helper"

class V3::MemoryStoreTest < ActiveSupport::TestCase
  setup do
    @chat    = Chat.create!(version: "v3")
    @message = @chat.messages.create!(role: "user", content: "hi")
    @store   = V3::MemoryStore.new
  end

  test "upsert inserts a row and stamps both created_by_* and last_updated_by_*" do
    result = @store.upsert(:user, "role", description: "d", body: "b",
                           provenance: {chat_id: @chat.id, message_id: @message.id})
    memory = result[:memory]

    assert result[:created]
    assert_equal @chat.id,    memory.created_by_chat_id
    assert_equal @message.id, memory.created_by_message_id
    assert_equal @chat.id,    memory.last_updated_by_chat_id
    assert_equal @message.id, memory.last_updated_by_message_id
  end

  test "upsert replace bumps last_updated_* but leaves created_by_* alone" do
    other_chat    = Chat.create!(version: "v3")
    other_message = other_chat.messages.create!(role: "user", content: "later")

    @store.upsert(:user, "role", description: "d", body: "first",
                  provenance: {chat_id: @chat.id, message_id: @message.id})

    result = @store.upsert(:user, "role", description: "d", body: "second",
                           provenance: {chat_id: other_chat.id, message_id: other_message.id})
    memory = result[:memory]

    refute result[:created]
    assert_equal "second",          memory.body
    assert_equal @chat.id,          memory.created_by_chat_id
    assert_equal @message.id,       memory.created_by_message_id
    assert_equal other_chat.id,     memory.last_updated_by_chat_id
    assert_equal other_message.id,  memory.last_updated_by_message_id
  end

  test "upsert with nil provenance leaves FKs null (manual create)" do
    result = @store.upsert(:user, "role", description: "d", body: "b", provenance: nil)
    memory = result[:memory]

    assert result[:created]
    assert_nil memory.created_by_chat_id
    assert_nil memory.last_updated_by_chat_id
  end

  test "find returns the matching entry or nil" do
    @store.upsert(:user, "role", description: "d", body: "b", provenance: nil)
    assert_equal "role", @store.find(:user, "role").slug
    assert_nil           @store.find(:user, "missing")
  end

  test "list returns relation ordered by slug" do
    @store.upsert(:user, "b-slug", description: "d", body: "b", provenance: nil)
    @store.upsert(:user, "a-slug", description: "d", body: "b", provenance: nil)
    slugs = @store.list(:user).map(&:slug)
    assert_equal %w[a-slug b-slug], slugs
  end

  test "delete returns true and removes the row" do
    @store.upsert(:user, "role", description: "d", body: "b", provenance: nil)
    assert @store.delete(:user, "role")
    assert_nil @store.find(:user, "role")
  end

  test "delete returns false when slug is not found" do
    refute @store.delete(:user, "missing")
  end

  test "load_all returns all four types as a hash of arrays" do
    @store.upsert(:user, "role", description: "d", body: "b", provenance: nil)
    all = @store.load_all
    assert_equal Memory::TYPES.map(&:to_sym), all.keys
    assert_equal 1, all[:user].size
    assert_equal 0, all[:feedback].size
  end

  test "render_for_prompt produces one section per type with slug/description/body" do
    @store.upsert(:user, "role", description: "Senior engineer", body: "Works at CM42.",
                  provenance: nil)
    rendered = @store.render_for_prompt
    assert_includes rendered, "## user"
    assert_includes rendered, "### role"
    assert_includes rendered, "_Senior engineer_"
    assert_includes rendered, "Works at CM42."
    assert_includes rendered, "## feedback"
    assert_includes rendered, "_(none)_"
  end

  test "recovers from ActiveRecord::RecordNotUnique by treating the conflict as an update" do
    # Simulate a race: two near-simultaneous upserts for the same (type, slug).
    @store.upsert(:user, "role", description: "d", body: "first", provenance: nil)

    # Bypass the find-or-initialize path to force the unique-index collision.
    @store.stub :fetch_or_build, Memory.new(type_tag: "user", slug: "role", description: "d", body: "second") do
      result = @store.upsert(:user, "role", description: "d", body: "third", provenance: nil)
      assert result[:memory].persisted?
      assert_equal "third", result[:memory].body
      refute result[:created]
    end
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/services/v3/memory_store_test.rb`
Expected: FAIL (`uninitialized constant V3::MemoryStore`).

- [ ] **Step 3: Write the service**

`app/services/v3/memory_store.rb`:

```ruby
module V3
  class MemoryStore
    def list(type)
      Memory.where(type_tag: type.to_s).order(:slug)
    end

    def find(type, slug)
      Memory.find_by(type_tag: type.to_s, slug: slug)
    end

    def upsert(type, slug, description:, body:, provenance:)
      memory  = fetch_or_build(type, slug)
      created = memory.new_record?

      memory.description = description
      memory.body        = body

      stamp_provenance(memory, provenance, created: created)

      begin
        memory.save!
      rescue ActiveRecord::RecordNotUnique
        memory = Memory.find_by!(type_tag: type.to_s, slug: slug)
        memory.update!(description: description, body: body)
        stamp_provenance(memory, provenance, created: false)
        memory.save!
        created = false
      end

      {memory: memory, created: created}
    end

    def delete(type, slug)
      memory = find(type, slug)
      return false unless memory
      memory.destroy
      true
    end

    def load_all
      Memory::TYPES.to_h { |t| [t.to_sym, list(t).to_a] }
    end

    def render_for_prompt
      lines = []
      load_all.each do |type, entries|
        lines << "## #{type}"
        if entries.empty?
          lines << "_(none)_"
        else
          entries.each do |e|
            lines << "### #{e.slug}"
            lines << "_#{e.description}_"
            lines << ""
            lines << e.body.to_s.strip
            lines << ""
          end
        end
        lines << ""
      end
      lines.join("\n").rstrip + "\n"
    end

    private

    def fetch_or_build(type, slug)
      Memory.find_or_initialize_by(type_tag: type.to_s, slug: slug)
    end

    def stamp_provenance(memory, provenance, created:)
      return if provenance.nil?
      chat_id    = provenance[:chat_id]
      message_id = provenance[:message_id]

      if created
        memory.created_by_chat_id         = chat_id
        memory.created_by_message_id      = message_id
      end
      memory.last_updated_by_chat_id    = chat_id
      memory.last_updated_by_message_id = message_id
    end
  end
end
```

- [ ] **Step 4: Run and confirm pass**

Run: `bin/rails test test/services/v3/memory_store_test.rb`
Expected: PASS (9 tests).

- [ ] **Step 5: Commit**

```bash
git add app/services/v3/memory_store.rb test/services/v3/memory_store_test.rb
git commit -m "feat(v3): MemoryStore service — DB-backed with provenance"
```

---

## Task 4: `V3::Tools::SaveMemory` with compression + provenance

**Files:**
- Create: `app/tools/v3/tools/save_memory.rb`
- Create: `test/tools/v3/tools/save_memory_test.rb`

- [ ] **Step 1: Write the failing test**

`test/tools/v3/tools/save_memory_test.rb`:

```ruby
require "test_helper"

class V3::Tools::SaveMemoryTest < ActiveSupport::TestCase
  setup do
    @chat    = Chat.create!(version: "v3")
    @message = @chat.messages.create!(role: "user", content: "hi")
  end

  def provenance
    @prov ||= -> { {chat_id: @chat.id, message_id: @message.id} }
  end

  test "creates a new entry, stamps provenance, returns created: true" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "b"
    )
    assert_equal({ok: true, type: "user", slug: "role", created: true}, result)

    memory = Memory.find_by(type_tag: "user", slug: "role")
    assert_equal @chat.id,    memory.created_by_chat_id
    assert_equal @message.id, memory.created_by_message_id
  end

  test "rejects unknown type" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "nope", slug: "s", description: "d", body: "b"
    )
    refute result[:ok]
    assert_match(/unknown type/i, result[:error])
  end

  test "rejects slug longer than 64 chars" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "x" * 65, description: "d", body: "b"
    )
    refute result[:ok]
  end

  test "rejects body longer than 500 chars" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "x" * 501
    )
    refute result[:ok]
    assert_match(/body too long/i, result[:error])
  end

  test "accepts body exactly 500 chars" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "x" * 500
    )
    assert result[:ok]
  end

  test "collapses runs of blank lines" do
    V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "first\n\n\n\nsecond"
    )
    stored = Memory.find_by!(type_tag: "user", slug: "role").body
    assert_includes stored, "first\n\nsecond"
    refute_match(/\n\n\n/, stored)
  end

  test "strips trailing whitespace from each line" do
    V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "a   \nb   "
    )
    stored = Memory.find_by!(type_tag: "user", slug: "role").body
    refute_match(/ +\n/, stored)
  end

  test "returns skipped: true on >= 80%% Jaccard similarity without bumping last_updated_*" do
    tool = V3::Tools::SaveMemory.new(provenance: provenance)
    tool.execute(type: "user", slug: "role", description: "d",
                 body: "one two three four five six seven eight nine ten")

    memory = Memory.find_by!(type_tag: "user", slug: "role")
    original_updated = memory.last_updated_by_message_id

    other_chat    = Chat.create!(version: "v3")
    other_message = other_chat.messages.create!(role: "user", content: "again")
    other_tool = V3::Tools::SaveMemory.new(provenance: -> {
      {chat_id: other_chat.id, message_id: other_message.id}
    })

    result = other_tool.execute(type: "user", slug: "role", description: "d",
                                body: "one two three four five six seven eight nine")
    assert result[:skipped], "expected skipped, got #{result.inspect}"

    memory.reload
    assert_equal original_updated, memory.last_updated_by_message_id,
                 "similarity short-circuit must not bump last_updated_*"
  end

  test "replace bumps last_updated_* provenance only" do
    V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "first body content"
    )

    other_chat    = Chat.create!(version: "v3")
    other_message = other_chat.messages.create!(role: "user", content: "later")
    V3::Tools::SaveMemory.new(provenance: -> {
      {chat_id: other_chat.id, message_id: other_message.id}
    }).execute(type: "user", slug: "role", description: "d",
               body: "completely different payload without overlap")

    memory = Memory.find_by!(type_tag: "user", slug: "role")
    assert_equal @chat.id,          memory.created_by_chat_id
    assert_equal @message.id,       memory.created_by_message_id
    assert_equal other_chat.id,     memory.last_updated_by_chat_id
    assert_equal other_message.id,  memory.last_updated_by_message_id
  end

  test "nil provenance creates a row with null FKs (manual create)" do
    result = V3::Tools::SaveMemory.new(provenance: nil).execute(
      type: "user", slug: "role", description: "d", body: "b"
    )
    assert result[:ok]
    memory = Memory.find_by!(type_tag: "user", slug: "role")
    assert_nil memory.created_by_chat_id
    assert_nil memory.last_updated_by_chat_id
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/tools/v3/tools/save_memory_test.rb`
Expected: FAIL (`uninitialized constant V3::Tools::SaveMemory`).

- [ ] **Step 3: Write the tool**

`app/tools/v3/tools/save_memory.rb`:

```ruby
require "set"

module V3
  module Tools
    class SaveMemory < RubyLLM::Tool
      MAX_BODY_CHARS       = 500
      SIMILARITY_THRESHOLD = 0.80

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

      def initialize(provenance: nil)
        super()
        @provenance = provenance
      end

      def execute(type:, slug:, description:, body:)
        return err("unknown type: #{type.inspect}") unless Memory::TYPES.include?(type.to_s)
        return err("slug must be 1-64 chars")       unless slug.is_a?(String) && (1..64).cover?(slug.length)
        return err("description required")          if description.to_s.strip.empty?
        return err("body required")                 if body.to_s.strip.empty?
        return err("body too long (max #{MAX_BODY_CHARS} chars); rewrite more tightly") if body.to_s.length > MAX_BODY_CHARS

        normalized_body = normalize_body(body)

        store    = V3::MemoryStore.new
        existing = store.find(type, slug)

        if existing && jaccard(existing.body, normalized_body) >= SIMILARITY_THRESHOLD
          return {ok: true, type: type, slug: slug, created: false, skipped: true}
        end

        result = store.upsert(type, slug,
                              description: description,
                              body:        normalized_body,
                              provenance:  resolved_provenance)
        {ok: true, type: type, slug: slug, created: result[:created]}
      rescue => e
        Rails.logger.error("[V3::Tools::SaveMemory] #{e.class}: #{e.message}")
        err("internal_error: #{e.message}")
      end

      private

      def err(message) = {ok: false, error: message}

      def resolved_provenance
        return nil if @provenance.nil?
        @provenance.call
      end

      def normalize_body(raw)
        raw.to_s
           .gsub(/[ \t]+(?=\n)/, "")
           .gsub(/\n{3,}/, "\n\n")
           .gsub(/\A\s*\n/, "")
           .rstrip
      end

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
    end
  end
end
```

- [ ] **Step 4: Run and confirm pass**

Run: `bin/rails test test/tools/v3/tools/save_memory_test.rb`
Expected: PASS (10 tests).

- [ ] **Step 5: Commit**

```bash
git add app/tools/v3/tools/save_memory.rb test/tools/v3/tools/save_memory_test.rb
git commit -m "feat(v3): SaveMemory tool — compression rules + provenance lambda"
```

---

## Task 5: `V3::Tools::DeleteMemory`

**Files:**
- Create: `app/tools/v3/tools/delete_memory.rb`
- Create: `test/tools/v3/tools/delete_memory_test.rb`

- [ ] **Step 1: Write the failing test**

`test/tools/v3/tools/delete_memory_test.rb`:

```ruby
require "test_helper"

class V3::Tools::DeleteMemoryTest < ActiveSupport::TestCase
  test "returns ok: true and removes the row when present" do
    Memory.create!(type_tag: "user", slug: "role", description: "d", body: "b")

    result = V3::Tools::DeleteMemory.new.execute(type: "user", slug: "role")

    assert_equal({ok: true, type: "user", slug: "role"}, result)
    assert_nil Memory.find_by(type_tag: "user", slug: "role")
  end

  test "returns not_found when slug is missing" do
    result = V3::Tools::DeleteMemory.new.execute(type: "user", slug: "missing")
    assert_equal({ok: false, error: "not_found"}, result)
  end

  test "rejects unknown type" do
    result = V3::Tools::DeleteMemory.new.execute(type: "nope", slug: "s")
    refute result[:ok]
    assert_match(/unknown type/i, result[:error])
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/tools/v3/tools/delete_memory_test.rb`
Expected: FAIL (`uninitialized constant V3::Tools::DeleteMemory`).

- [ ] **Step 3: Write the tool**

`app/tools/v3/tools/delete_memory.rb`:

```ruby
module V3
  module Tools
    class DeleteMemory < RubyLLM::Tool
      description <<~DESC
        Delete a previously saved memory. Use when the user says to forget
        something, when an entry is no longer accurate, or during the
        consolidation pass to remove duplicates or stale entries.
      DESC

      param :type, type: :string, desc: "One of: user, feedback, project, reference"
      param :slug, type: :string, desc: "Slug of the memory to delete"

      def initialize(provenance: nil)
        super()
        @provenance = provenance   # accepted for uniformity; not consulted
      end

      def execute(type:, slug:)
        return {ok: false, error: "unknown type: #{type.inspect}"} unless Memory::TYPES.include?(type.to_s)

        if V3::MemoryStore.new.delete(type, slug)
          {ok: true, type: type, slug: slug}
        else
          {ok: false, error: "not_found"}
        end
      rescue => e
        Rails.logger.error("[V3::Tools::DeleteMemory] #{e.class}: #{e.message}")
        {ok: false, error: "internal_error: #{e.message}"}
      end
    end
  end
end
```

- [ ] **Step 4: Run and confirm pass**

Run: `bin/rails test test/tools/v3/tools/delete_memory_test.rb`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add app/tools/v3/tools/delete_memory.rb test/tools/v3/tools/delete_memory_test.rb
git commit -m "feat(v3): DeleteMemory tool — DB-backed"
```

---

## Task 6: `V3::ChatAgent` + prompt template

**Files:**
- Create: `app/agents/v3/chat_agent.rb`
- Create: `app/agents/v3/chat_agent.prompt.md`
- Create: `test/agents/v3/chat_agent_test.rb`

- [ ] **Step 1: Write the failing test**

`test/agents/v3/chat_agent_test.rb`:

```ruby
require "test_helper"

class V3::ChatAgentTest < ActiveSupport::TestCase
  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V3::ChatAgent.chat_kwargs[:model]
  end

  test "registers SaveMemory and DeleteMemory" do
    chat  = Chat.create!(version: "v3")
    agent = V3::ChatAgent.find(chat.id)
    tool_classes = agent.tools.values.map(&:class)
    assert_includes tool_classes, V3::Tools::SaveMemory
    assert_includes tool_classes, V3::Tools::DeleteMemory
  end

  test "SaveMemory provenance lambda resolves to the chat's latest user message" do
    chat    = Chat.create!(version: "v3")
    message = chat.messages.create!(role: "user", content: "hi")

    agent   = V3::ChatAgent.find(chat.id)
    save    = agent.tools.values.detect { |t| t.is_a?(V3::Tools::SaveMemory) }
    prov    = save.instance_variable_get(:@provenance).call

    assert_equal chat.id,    prov[:chat_id]
    assert_equal message.id, prov[:message_id]
  end

  test "renders current memories into the system prompt" do
    Memory.create!(type_tag: "user", slug: "role", description: "Senior engineer", body: "Works at CM42.")
    chat  = Chat.create!(version: "v3")
    agent = V3::ChatAgent.find(chat.id)
    prompt = agent.chat.messages.find { |m| m.role == :system }&.content.to_s
    assert_includes prompt, "Senior engineer"
    assert_includes prompt, "Works at CM42."
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/agents/v3/chat_agent_test.rb`
Expected: FAIL (`uninitialized constant V3::ChatAgent`).

- [ ] **Step 3: Write the prompt template**

`app/agents/v3/chat_agent.prompt.md`:

```markdown
You are Memory Bank, a personal chat assistant with a persistent, database-backed memory system.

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

- [ ] **Step 4: Write the agent**

`app/agents/v3/chat_agent.rb`:

```ruby
module V3
  class ChatAgent < RubyLLM::Agent
    chat_model Chat
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v3/chat_agent.prompt.md")).freeze

    instructions -> {
      format(PROMPT_TEMPLATE,
        current_date: Date.current.iso8601,
        memories:     V3::MemoryStore.new.render_for_prompt
      )
    }

    tools do
      runtime_chat = chat
      [
        V3::Tools::SaveMemory.new(provenance: -> {
          latest_message = runtime_chat.messages.where(role: "user").order(:id).last
          {chat_id: runtime_chat.id, message_id: latest_message&.id}
        }),
        V3::Tools::DeleteMemory.new
      ]
    end
  end
end
```

- [ ] **Step 5: Run and confirm pass**

Run: `bin/rails test test/agents/v3/chat_agent_test.rb`
Expected: PASS (4 tests).

- [ ] **Step 6: Commit**

```bash
git add app/agents/v3 test/agents/v3/chat_agent_test.rb
git commit -m "feat(v3): ChatAgent wired with provenance lambda"
```

---

## Task 7: `V3::ConsolidationAgent` + prompt template + `consolidate!`

**Files:**
- Create: `app/agents/v3/consolidation_agent.rb`
- Create: `app/agents/v3/consolidation_agent.prompt.md`
- Create: `test/agents/v3/consolidation_agent_test.rb`

- [ ] **Step 1: Write the failing test**

`test/agents/v3/consolidation_agent_test.rb`:

```ruby
require "test_helper"

class V3::ConsolidationAgentTest < ActiveSupport::TestCase
  setup do
    @chat = Chat.create!(version: "v3")
    1.upto(15) do |i|
      @chat.messages.create!(role: "user",      content: "u#{i}")
      @chat.messages.create!(role: "assistant", content: "a#{i}")
    end
  end

  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V3::ConsolidationAgent.chat_kwargs[:model]
  end

  test "registers SaveMemory and DeleteMemory" do
    tools = V3::ConsolidationAgent.tools.is_a?(Proc) ? V3::ConsolidationAgent.tools.call : Array(V3::ConsolidationAgent.tools)
    tool_classes = tools.map(&:class)
    assert_includes tool_classes, V3::Tools::SaveMemory
    assert_includes tool_classes, V3::Tools::DeleteMemory
  end

  test "build_context resolves the boundary message at position boundary_user_count" do
    context = V3::ConsolidationAgent.build_context(chat: @chat, boundary: 15)
    assert_equal 15, context[:boundary]
    assert_includes context[:transcript], "u15"
    assert_includes context[:transcript], "u1"
    # Memory state section is present even when empty
    assert_includes context[:memory_state], "## user"
  end

  test "boundary_message is the Nth user message (not the newest)" do
    # Add two more user messages after the 15th boundary was reached.
    @chat.messages.create!(role: "user", content: "u16")
    @chat.messages.create!(role: "user", content: "u17")

    boundary_message = V3::ConsolidationAgent.boundary_message(chat: @chat, boundary: 15)
    assert_equal "u15", boundary_message.content
  end

  test "touched_memories_for_window lists only rows updated/created by window messages" do
    window_ids = @chat.messages.where(role: "user").order(:id).pluck(:id)
    in_window_msg  = Message.find(window_ids[3])
    out_window_msg = @chat.messages.create!(role: "user", content: "unrelated")

    in_memory  = Memory.create!(type_tag: "user", slug: "in",  description: "d", body: "b",
                                created_by_chat: @chat, created_by_message: in_window_msg,
                                last_updated_by_chat: @chat, last_updated_by_message: in_window_msg)
    out_memory = Memory.create!(type_tag: "user", slug: "out", description: "d", body: "b",
                                created_by_chat: @chat, created_by_message: out_window_msg,
                                last_updated_by_chat: @chat, last_updated_by_message: out_window_msg)

    touched = V3::ConsolidationAgent.touched_memories_for_window(chat: @chat, boundary: 15)
    assert_includes   touched, in_memory
    refute_includes   touched, out_memory
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/agents/v3/consolidation_agent_test.rb`
Expected: FAIL (`uninitialized constant V3::ConsolidationAgent`).

- [ ] **Step 3: Write the prompt template**

`app/agents/v3/consolidation_agent.prompt.md`:

```markdown
You are the Memory Bank consolidation agent. You run in the background every 15 user messages of a chat. Your job is to keep the memory store compact and accurate.

You are at user message %{boundary} of this chat.

# Current memory state

%{memory_state}

# Last 15 user messages + assistant replies (window transcript)

%{transcript}

# Memories touched during this window

%{touched}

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

- [ ] **Step 4: Write the agent**

`app/agents/v3/consolidation_agent.rb`:

```ruby
module V3
  class ConsolidationAgent < RubyLLM::Agent
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v3/consolidation_agent.prompt.md")).freeze

    tools do
      [V3::Tools::SaveMemory.new, V3::Tools::DeleteMemory.new]
    end

    # Public entry point used by V3::ConsolidateMemoriesJob.
    # Returns {saves_count:, updates_count:, deletes_count:, summary_operations:}.
    # Raises RubyLLM::Error on LLM failures; the job catches and records.
    #
    # Test doubles replace this method via RubyLLMStub.script_consolidation.
    def self.consolidate!(chat:, boundary:)
      boundary_msg = boundary_message(chat: chat, boundary: boundary)
      context      = build_context(chat: chat, boundary: boundary)
      system_text  = format(PROMPT_TEMPLATE,
        boundary:     context[:boundary],
        memory_state: context[:memory_state],
        transcript:   context[:transcript],
        touched:      context[:touched]
      )

      provenance = -> { {chat_id: chat.id, message_id: boundary_msg&.id} }
      tools_array = [
        V3::Tools::SaveMemory.new(provenance: provenance),
        V3::Tools::DeleteMemory.new
      ]

      tool_results = []
      llm_chat = RubyLLM.chat(model: chat_kwargs[:model])
        .with_instructions(system_text)
        .with_tools(*tools_array)

      llm_chat.on_tool_result { |result| tool_results << result }
      llm_chat.ask("Run the consolidation now.")

      aggregate(tool_results)
    end

    def self.build_context(chat:, boundary:)
      {
        boundary:     boundary,
        memory_state: V3::MemoryStore.new.render_for_prompt,
        transcript:   render_transcript(window_messages(chat: chat, boundary: boundary)),
        touched:      render_touched(touched_memories_for_window(chat: chat, boundary: boundary))
      }
    end

    def self.boundary_message(chat:, boundary:)
      chat.messages.where(role: "user").order(:id).offset(boundary - 1).first
    end

    def self.window_message_ids(chat:, boundary:)
      chat.messages
          .where(role: "user")
          .order(:id)
          .offset(boundary - 15)
          .limit(15)
          .pluck(:id)
    end

    def self.window_messages(chat:, boundary:)
      ids = window_message_ids(chat: chat, boundary: boundary)
      return [] if ids.empty?
      chat.messages.where("id >= ?", ids.first).order(:id).to_a
    end

    def self.touched_memories_for_window(chat:, boundary:)
      ids = window_message_ids(chat: chat, boundary: boundary)
      return Memory.none if ids.empty?
      Memory.where(last_updated_by_message_id: ids)
            .or(Memory.where(created_by_message_id: ids))
    end

    def self.render_transcript(messages)
      messages
        .reject { |m| m.role == "tool" }
        .map { |m| "#{m.role}: #{m.content.to_s.strip}" }
        .join("\n\n")
    end

    def self.render_touched(relation)
      memories = relation.to_a
      return "(none)" if memories.empty?
      memories.map { |m| "#{m.type_tag}/#{m.slug}: #{m.description}" }.join("\n")
    end

    def self.aggregate(results)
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
end
```

- [ ] **Step 5: Run and confirm pass**

Run: `bin/rails test test/agents/v3/consolidation_agent_test.rb`
Expected: PASS (5 tests).

- [ ] **Step 6: Commit**

```bash
git add app/agents/v3/consolidation_agent.rb app/agents/v3/consolidation_agent.prompt.md test/agents/v3/consolidation_agent_test.rb
git commit -m "feat(v3): ConsolidationAgent with DB-driven window context"
```

---

## Task 8: Extend `RubyLLMStub` for V3 agents

**Files:**
- Modify: `test/support/ruby_llm_stub.rb`
- Create: `test/support/ruby_llm_stub_v3_test.rb`

- [ ] **Step 1: Write the failing test**

`test/support/ruby_llm_stub_v3_test.rb`:

```ruby
require "test_helper"

class RubyLLMStubV3Test < ActiveSupport::TestCase
  teardown do
    RubyLLMStub.reset!(V3::ChatAgent)
    RubyLLMStub.reset_consolidation!(V3::ConsolidationAgent)
  end

  test "script injects provenance lambda into V3 SaveMemory so inserts stamp FKs" do
    chat = Chat.create!(version: "v3")

    RubyLLMStub.script(V3::ChatAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "user", slug: "role", description: "d", body: "Works at CM42."
      t.reply "Saved."
    end

    V3::ChatAgent.find(chat.id).ask("Hi, I'm a senior engineer.")

    memory = Memory.find_by!(type_tag: "user", slug: "role")
    assert_equal chat.id, memory.created_by_chat_id
    assert_equal chat.messages.where(role: "user").last.id, memory.created_by_message_id
  end

  test "script_consolidation injects provenance bound to the boundary message" do
    chat = Chat.create!(version: "v3")
    1.upto(15) { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    boundary_msg = chat.messages.where(role: "user").order(:id).last

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "project", slug: "v3", description: "d", body: "Moving to DB storage."
    end

    result = V3::ConsolidationAgent.consolidate!(chat: chat, boundary: 15)
    assert_equal 1, result[:saves_count]

    memory = Memory.find_by!(type_tag: "project", slug: "v3")
    assert_equal chat.id,         memory.created_by_chat_id
    assert_equal boundary_msg.id, memory.created_by_message_id
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/support/ruby_llm_stub_v3_test.rb`
Expected: FAIL (provenance FKs come back nil because the stub instantiates tools with no args).

- [ ] **Step 3: Replace `ScriptedChat#ask` + `script_consolidation` to wire provenance**

Replace the `ScriptedChat` class and the `script_consolidation` singleton method in `test/support/ruby_llm_stub.rb`. Here is the full updated file:

```ruby
require "ostruct"
require "securerandom"

module RubyLLMStub
  class Turn
    attr_reader :tool_calls, :final_reply

    def initialize
      @tool_calls = []
      @final_reply = ""
    end

    def tool_call(tool_class, **args)
      @tool_calls << {tool_class: tool_class, args: args}
    end

    def reply(text) = @final_reply = text
  end

  class ScriptedChat
    def initialize(chat_record, script)
      @chat = chat_record
      @script = script
    end

    def ask(content)
      user_message = @chat.messages.create!(role: "user", content: content)

      assistant = @chat.messages.create!(role: "assistant", content: @script.final_reply)
      @script.tool_calls.each do |tc|
        tool = RubyLLMStub.build_tool(tc[:tool_class], chat: @chat, message: user_message)
        tool.execute(**tc[:args])
        assistant.tool_calls.create!(
          tool_call_id: "call_#{SecureRandom.hex(8)}",
          name: tool.name,
          arguments: tc[:args].transform_keys(&:to_s)
        )
      end

      OpenStruct.new(
        content: @script.final_reply,
        tool_calls: @script.tool_calls.map { |tc| {name: tc[:tool_class].new.name, arguments: tc[:args]} }
      )
    end
  end

  @scripts = {}
  @consolidation_scripts = {}

  class << self
    def script(agent_class, &block)
      turn = Turn.new
      block.call(turn)
      @scripts[agent_class] = turn

      agent_class.singleton_class.send(:alias_method, :__original_find, :find) unless agent_class.singleton_class.method_defined?(:__original_find)
      agent_class.define_singleton_method(:find) do |id, **|
        chat = Chat.find(id)
        ScriptedChat.new(chat, RubyLLMStub.scripts[agent_class])
      end
    end

    def reset!(agent_class)
      @scripts.delete(agent_class)
      if agent_class.singleton_class.method_defined?(:__original_find)
        agent_class.singleton_class.send(:alias_method, :find, :__original_find)
        agent_class.singleton_class.send(:remove_method, :__original_find)
      end
    end

    def scripts = @scripts

    def script_consolidation(agent_class, &block)
      turn = Turn.new
      block.call(turn)
      @consolidation_scripts[agent_class] = turn

      unless agent_class.singleton_class.method_defined?(:__original_consolidate!)
        agent_class.singleton_class.send(:alias_method, :__original_consolidate!, :consolidate!)
      end

      agent_class.define_singleton_method(:consolidate!) do |chat:, boundary:|
        turn    = RubyLLMStub.consolidation_scripts[agent_class]
        boundary_msg = agent_class.respond_to?(:boundary_message) ? agent_class.boundary_message(chat: chat, boundary: boundary) : nil
        results = turn.tool_calls.map do |tc|
          tool = RubyLLMStub.build_tool(tc[:tool_class], chat: chat, message: boundary_msg)
          tool.execute(**tc[:args])
        end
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

    # Constructs a tool instance, passing `provenance:` only when the tool's
    # initializer accepts that kwarg. Backward-compatible with V1/V2 tools
    # whose `initialize` takes no arguments.
    def build_tool(tool_class, chat:, message:)
      params = tool_class.instance_method(:initialize).parameters
      if params.any? { |_, name| name == :provenance }
        tool_class.new(provenance: -> { {chat_id: chat&.id, message_id: message&.id} })
      else
        tool_class.new
      end
    end

    # Mirrors V2/V3 ConsolidationAgent.aggregate so tests never depend on real LLM output.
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
end
```

- [ ] **Step 4: Run full stub test suite to confirm V1/V2 still pass**

Run: `bin/rails test test/support test/agents test/tools test/jobs`
Expected: all tests pass (no regression on V1/V2).

- [ ] **Step 5: Run the new V3 stub test**

Run: `bin/rails test test/support/ruby_llm_stub_v3_test.rb`
Expected: PASS (2 tests).

- [ ] **Step 6: Commit**

```bash
git add test/support/ruby_llm_stub.rb test/support/ruby_llm_stub_v3_test.rb
git commit -m "test(v3): RubyLLMStub builds V3 tools with provenance lambdas"
```

---

## Task 9: `V3::ConsolidateMemoriesJob`

**Files:**
- Create: `app/jobs/v3/consolidate_memories_job.rb`
- Create: `test/jobs/v3/consolidate_memories_job_test.rb`

- [ ] **Step 1: Write the failing test**

`test/jobs/v3/consolidate_memories_job_test.rb`:

```ruby
require "test_helper"

class V3::ConsolidateMemoriesJobTest < ActiveJob::TestCase
  setup do
    Turbo::StreamsChannel.stubs(:broadcast_append_to)
    Turbo::StreamsChannel.stubs(:broadcast_replace_to)
  end

  teardown { RubyLLMStub.reset_consolidation!(V3::ConsolidationAgent) }

  def build_chat_with_15_user_messages
    chat = Chat.create!(version: "v3")
    1.upto(15) { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    chat
  end

  test "creates ConsolidationEvent with correct counts" do
    chat = build_chat_with_15_user_messages

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory, type: "user", slug: "role",
                  description: "d", body: "Senior engineer"
    end

    assert_difference -> { ConsolidationEvent.count }, 1 do
      V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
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

  test "stamps provenance to boundary user message" do
    chat = build_chat_with_15_user_messages
    boundary_msg = chat.messages.where(role: "user").order(:id).last

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory, type: "project", slug: "x",
                  description: "d", body: "something"
    end

    V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

    memory = Memory.find_by!(type_tag: "project", slug: "x")
    assert_equal boundary_msg.id, memory.created_by_message_id
    assert_equal boundary_msg.id, memory.last_updated_by_message_id
  end

  test "is idempotent on (chat_id, boundary) when no error" do
    chat = build_chat_with_15_user_messages
    ConsolidationEvent.create!(chat: chat, user_message_count: 15)

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) { |_| }

    assert_no_difference -> { ConsolidationEvent.count } do
      V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
    end
  end

  test "no-ops when chat has been deleted" do
    assert_nothing_raised do
      V3::ConsolidateMemoriesJob.perform_now(chat_id: 999_999, boundary_user_count: 15)
    end
    assert_equal 0, ConsolidationEvent.count
  end

  test "records error when ConsolidationAgent raises" do
    chat = build_chat_with_15_user_messages
    V3::ConsolidationAgent.stubs(:consolidate!).raises(RubyLLM::Error.new("boom"))

    V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

    event = ConsolidationEvent.find_by!(chat_id: chat.id, user_message_count: 15)
    assert_equal "boom", event.error
    assert_equal 0,      event.saves_count
  end

  test "retries by overwriting a prior errored event" do
    chat = build_chat_with_15_user_messages
    ConsolidationEvent.create!(chat: chat, user_message_count: 15, error: "previous failure")

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory, type: "user", slug: "role",
                  description: "d", body: "b"
    end

    V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

    event = ConsolidationEvent.find_by!(chat_id: chat.id, user_message_count: 15)
    assert_nil   event.error
    assert_equal 1, event.saves_count
  end

  test "broadcasts consolidation chip append and memories-panel replace" do
    chat = build_chat_with_15_user_messages

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory, type: "user", slug: "role",
                  description: "d", body: "b"
    end

    Turbo::StreamsChannel.expects(:broadcast_append_to).with(
      "chat_#{chat.id}", has_entries(target: "messages", partial: "v3/chats/consolidation_chip")
    ).once
    Turbo::StreamsChannel.expects(:broadcast_replace_to).with(
      "chat_#{chat.id}", has_entries(target: "memories-panel", partial: "v3/memories/panel")
    ).once

    V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/jobs/v3/consolidate_memories_job_test.rb`
Expected: FAIL (`uninitialized constant V3::ConsolidateMemoriesJob`).

- [ ] **Step 3: Write the job**

`app/jobs/v3/consolidate_memories_job.rb`:

```ruby
module V3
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
        result = V3::ConsolidationAgent.consolidate!(chat: chat, boundary: boundary_user_count)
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
        Rails.logger.error("[V3::ConsolidateMemoriesJob] #{e.class}: #{e.message}")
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

- [ ] **Step 4: Run and confirm pass**

Run: `bin/rails test test/jobs/v3/consolidate_memories_job_test.rb`
Expected: PASS (7 tests). (Broadcast tests will pass because the partial paths are referenced as strings; actual rendering happens only in system/integration tests.)

- [ ] **Step 5: Commit**

```bash
git add app/jobs/v3/consolidate_memories_job.rb test/jobs/v3/consolidate_memories_job_test.rb
git commit -m "feat(v3): ConsolidateMemoriesJob — boundary provenance + Turbo broadcasts"
```

---

## Task 10: V3 routes + layout shell

**Files:**
- Modify: `config/routes.rb`
- Create: `app/views/layouts/v3.html.erb`
- Create: `app/assets/stylesheets/v3.css`
- Modify: `test/integration/routes_test.rb` (append V3 route assertions)

- [ ] **Step 1: Write the failing integration test**

Append to `test/integration/routes_test.rb` (create the file if it doesn't exist — confirm with `bin/rails test test/integration/routes_test.rb` to see its current state):

```ruby
  test "V3 chats and memories routes resolve" do
    assert_routing "/v3/chats",                  controller: "v3/chats",    action: "index"
    assert_routing({method: :post, path: "/v3/chats"}, controller: "v3/chats", action: "create")
    assert_routing({method: :post, path: "/v3/chats/1/messages"}, controller: "v3/messages", action: "create", chat_id: "1")
    assert_routing "/v3/memories",                               controller: "v3/memories", action: "index"
    assert_routing({method: :patch, path: "/v3/memories/user/role"}, controller: "v3/memories", action: "update", type: "user", slug: "role")
    assert_routing({method: :delete, path: "/v3/memories/user/role"}, controller: "v3/memories", action: "destroy", type: "user", slug: "role")
  end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/integration/routes_test.rb -n /V3/`
Expected: FAIL (routes not defined).

- [ ] **Step 3: Add the routes**

Append to `config/routes.rb` inside `Rails.application.routes.draw do ... end`, after the `namespace :v2` block:

```ruby
  namespace :v3 do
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

(Note: route assertions pass before the controllers exist; Rails resolves routes lazily.)

- [ ] **Step 4: Write the V3 layout**

`app/views/layouts/v3.html.erb`:

```erb
<!DOCTYPE html>
<html>
  <head>
    <title>Memory Bank · V3</title>
    <%= csrf_meta_tags %>
    <%= csp_meta_tag %>
    <%= stylesheet_link_tag "v1", "data-turbo-track": "reload" %>
    <%= stylesheet_link_tag "v3", "data-turbo-track": "reload" %>
    <%= javascript_importmap_tags %>
  </head>
  <body>
    <main class="v1-app">
      <%= yield %>
    </main>
  </body>
</html>
```

(Reusing `v1.css` for the core three-column layout; `v3.css` only adds V3-specific styles.)

- [ ] **Step 5: Write the V3 stylesheet**

`app/assets/stylesheets/v3.css`:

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
.v1-app .memory-provenance {
  margin-top: 0.25rem;
  font-size: 0.75rem;
  color: #6b7280;
}
.v1-app .memory-provenance a {
  color: #2563eb;
  text-decoration: none;
}
.v1-app .memory-provenance a:hover {
  text-decoration: underline;
}
```

- [ ] **Step 6: Run and confirm pass**

Run: `bin/rails test test/integration/routes_test.rb`
Expected: PASS (V3 routing assertions succeed).

- [ ] **Step 7: Commit**

```bash
git add config/routes.rb app/views/layouts/v3.html.erb app/assets/stylesheets/v3.css test/integration/routes_test.rb
git commit -m "feat(v3): routes, v3 layout, v3.css"
```

---

## Task 11: `V3::ChatsController` + chat views

**Files:**
- Create: `app/controllers/v3/application_controller.rb`
- Create: `app/controllers/v3/chats_controller.rb`
- Create: `app/views/v3/chats/index.html.erb`
- Create: `app/views/v3/chats/show.html.erb`
- Create: `app/views/v3/chats/_sidebar.html.erb`
- Create: `app/views/v3/chats/_message.html.erb`
- Create: `app/views/v3/chats/_tool_call_chip.html.erb`
- Create: `app/views/v3/chats/_composer.html.erb`
- Create: `app/views/v3/chats/_consolidation_chip.html.erb`
- Create: `test/controllers/v3/chats_controller_test.rb`

- [ ] **Step 1: Write the failing test**

`test/controllers/v3/chats_controller_test.rb`:

```ruby
require "test_helper"

class V3::ChatsControllerTest < ActionDispatch::IntegrationTest
  test "index lists only v3 chats" do
    v1_chat = Chat.create!(version: "v1", title: "v1 chat")
    v3_chat = Chat.create!(version: "v3", title: "v3 chat")

    get v3_chats_path
    assert_response :success
    assert_match "v3 chat", response.body
    assert_no_match "v1 chat", response.body
  end

  test "create makes a v3 chat and redirects to show" do
    assert_difference -> { Chat.where(version: "v3").count }, 1 do
      post v3_chats_path
    end
    assert_redirected_to v3_chat_path(Chat.where(version: "v3").last)
  end

  test "show renders message bubbles and the memories panel" do
    chat = Chat.create!(version: "v3")
    chat.messages.create!(role: "user",      content: "Hi there")
    chat.messages.create!(role: "assistant", content: "Hello back")
    Memory.create!(type_tag: "user", slug: "role", description: "Senior engineer", body: "CM42")

    get v3_chat_path(chat)
    assert_response :success
    assert_match "Hi there",       response.body
    assert_match "Hello back",     response.body
    assert_match "Senior engineer", response.body
  end

  test "show renders consolidation chip in the timeline" do
    chat = Chat.create!(version: "v3")
    chat.messages.create!(role: "user", content: "Hi")
    ConsolidationEvent.create!(chat: chat, user_message_count: 15,
                               saves_count: 2, updates_count: 1, deletes_count: 0,
                               summary_operations: [{op: "save", type: "user", slug: "role"}])

    get v3_chat_path(chat)
    assert_match "consolidation-chip", response.body
    assert_match "Memory consolidated at message 15", response.body
  end

  test "destroy removes the chat" do
    chat = Chat.create!(version: "v3")
    assert_difference -> { Chat.count }, -1 do
      delete v3_chat_path(chat)
    end
    assert_redirected_to v3_chats_path
  end

  test "show rejects non-v3 chats" do
    v1_chat = Chat.create!(version: "v1")
    get v3_chat_path(v1_chat)
    assert_response :not_found
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/controllers/v3/chats_controller_test.rb`
Expected: FAIL (`uninitialized constant V3::ChatsController`).

- [ ] **Step 3: Application controller for V3**

`app/controllers/v3/application_controller.rb`:

```ruby
module V3
  class ApplicationController < ::ApplicationController
    layout "v3"
  end
end
```

- [ ] **Step 4: Chats controller**

`app/controllers/v3/chats_controller.rb`:

```ruby
module V3
  class ChatsController < ApplicationController
    before_action :set_chat, only: %i[show destroy]

    def index
      @chats = Chat.where(version: "v3").order(updated_at: :desc)
    end

    def show
      @chats    = Chat.where(version: "v3").order(updated_at: :desc)
      @messages = @chat.messages.order(:created_at)
      @events   = @chat.consolidation_events.order(:created_at)
      @timeline = (@messages + @events).sort_by(&:created_at)
      @memories = V3::MemoryStore.new.load_all
    end

    def create
      chat = V3::ChatAgent.create!(version: "v3")
      redirect_to v3_chat_path(chat)
    end

    def destroy
      @chat.destroy
      redirect_to v3_chats_path
    end

    private

    def set_chat
      @chat = Chat.where(version: "v3").find(params[:id])
    end
  end
end
```

- [ ] **Step 5: Chat index view**

`app/views/v3/chats/index.html.erb`:

```erb
<section class="chats-list">
  <%= render "v3/chats/sidebar", chats: @chats, current_chat: nil %>
  <%= button_to "New chat", v3_chats_path, method: :post %>
</section>
<section class="chat-thread empty-state">
  <p>Pick a chat or start a new one.</p>
</section>
<aside class="memories-panel" id="memories-panel">
  <em>No chat selected.</em>
</aside>
```

- [ ] **Step 6: Chat show view**

`app/views/v3/chats/show.html.erb`:

```erb
<section class="chats-list">
  <%= render "v3/chats/sidebar", chats: @chats, current_chat: @chat %>
  <%= button_to "New chat", v3_chats_path, method: :post %>
</section>

<section class="chat-thread" id="chat-thread">
  <%= turbo_stream_from dom_id(@chat) %>
  <div id="messages">
    <% @timeline.each do |item| %>
      <% if item.is_a?(ConsolidationEvent) %>
        <%= render "v3/chats/consolidation_chip", event: item %>
      <% else %>
        <%= render "v3/chats/message", message: item %>
      <% end %>
    <% end %>
  </div>
  <%= render "v3/chats/composer", chat: @chat %>
</section>

<aside class="memories-panel" id="memories-panel">
  <%= render "v3/memories/panel", memories: @memories %>
</aside>
```

- [ ] **Step 7: Chat sidebar partial**

`app/views/v3/chats/_sidebar.html.erb`:

```erb
<nav aria-label="Chats">
  <% chats.each do |chat| %>
    <%= link_to (chat.title.presence || "Untitled"), v3_chat_path(chat),
        class: ("active" if current_chat&.id == chat.id) %>
  <% end %>
</nav>
```

- [ ] **Step 8: Message partial**

`app/views/v3/chats/_message.html.erb`:

```erb
<div class="message <%= message.role %>" id="<%= dom_id(message) %>">
  <p><%= simple_format(message.content) %></p>
  <% message.tool_calls.each do |tc| %>
    <%= render "v3/chats/tool_call_chip", tool_call: tc %>
  <% end %>
</div>
```

- [ ] **Step 9: Tool call chip partial**

`app/views/v3/chats/_tool_call_chip.html.erb`:

```erb
<span class="tool-call-chip">
  <%= tool_call.name %>
  <% if tool_call.arguments["type"] && tool_call.arguments["slug"] %>
    → <%= tool_call.arguments["type"] %>/<%= tool_call.arguments["slug"] %>
  <% end %>
</span>
```

- [ ] **Step 10: Composer partial**

`app/views/v3/chats/_composer.html.erb`:

```erb
<%= form_with url: v3_chat_messages_path(chat), method: :post,
              data: { controller: "chat-form" }, class: "composer" do |f| %>
  <%= f.text_area :content, placeholder: "Message", rows: 2,
                  data: { "chat-form-target": "textarea" } %>
  <%= f.submit "Send" %>
<% end %>
```

- [ ] **Step 11: Consolidation chip partial**

`app/views/v3/chats/_consolidation_chip.html.erb`:

```erb
<div class="consolidation-chip <%= "error" if event.error %>" id="<%= dom_id(event) %>"
     title="<%= event.summary_operations.to_json %>">
  <% if event.error %>
    — Memory consolidation failed at message <%= event.user_message_count %>:
    <%= event.error %> —
  <% else %>
    — Memory consolidated at message <%= event.user_message_count %> —
    <%= event.saves_count %> added · <%= event.updates_count %> updated · <%= event.deletes_count %> removed
  <% end %>
</div>
```

- [ ] **Step 12: Run and confirm pass**

Run: `bin/rails test test/controllers/v3/chats_controller_test.rb`
Expected: PASS (6 tests).

- [ ] **Step 13: Commit**

```bash
git add app/controllers/v3 app/views/v3/chats test/controllers/v3/chats_controller_test.rb
git commit -m "feat(v3): ChatsController + chat thread views with consolidation chip"
```

---

## Task 12: `V3::MessagesController` + enqueue on boundary

**Files:**
- Create: `app/controllers/v3/messages_controller.rb`
- Create: `app/views/v3/messages/create.turbo_stream.erb`
- Create: `app/views/v3/messages/error.turbo_stream.erb`
- Create: `test/controllers/v3/messages_controller_test.rb`

- [ ] **Step 1: Write the failing test**

`test/controllers/v3/messages_controller_test.rb`:

```ruby
require "test_helper"

class V3::MessagesControllerTest < ActionDispatch::IntegrationTest
  teardown { RubyLLMStub.reset!(V3::ChatAgent) }

  test "create persists user and assistant messages and renders Turbo Stream" do
    chat = Chat.create!(version: "v3")
    RubyLLMStub.script(V3::ChatAgent) do |t|
      t.reply "ok"
    end

    post v3_chat_messages_path(chat), params: {content: "hello"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_response :success
    assert_match "hello", response.body
    assert_match "ok",    response.body
    assert_equal 2, chat.messages.reload.count
  end

  test "assigns chat title on first message" do
    chat = Chat.create!(version: "v3")
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }

    post v3_chat_messages_path(chat), params: {content: "quick brown fox"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_equal "quick brown fox", chat.reload.title
  end

  test "enqueues ConsolidateMemoriesJob on the 15th user message" do
    chat = Chat.create!(version: "v3")
    14.times { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }

    assert_enqueued_with(job: V3::ConsolidateMemoriesJob, args: [{chat_id: chat.id, boundary_user_count: 15}]) do
      post v3_chat_messages_path(chat), params: {content: "msg 15"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "does not enqueue on the 16th user message" do
    chat = Chat.create!(version: "v3")
    15.times { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }

    assert_no_enqueued_jobs(only: V3::ConsolidateMemoriesJob) do
      post v3_chat_messages_path(chat), params: {content: "msg 16"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "enqueues again on the 30th user message" do
    chat = Chat.create!(version: "v3")
    29.times { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }

    assert_enqueued_with(job: V3::ConsolidateMemoriesJob, args: [{chat_id: chat.id, boundary_user_count: 30}]) do
      post v3_chat_messages_path(chat), params: {content: "msg 30"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "renders error Turbo Stream on RubyLLM::Error" do
    chat = Chat.create!(version: "v3")
    V3::ChatAgent.stubs(:find).raises(RubyLLM::Error.new("down"))

    post v3_chat_messages_path(chat), params: {content: "hi"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_response :service_unavailable
    assert_match "Gemini request failed", response.body
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/controllers/v3/messages_controller_test.rb`
Expected: FAIL (`uninitialized constant V3::MessagesController`).

- [ ] **Step 3: Write the controller**

`app/controllers/v3/messages_controller.rb`:

```ruby
module V3
  class MessagesController < ApplicationController
    def create
      @chat = Chat.where(version: "v3").find(params[:chat_id])
      content = params.require(:content)

      assign_title_if_blank(content)

      V3::ChatAgent.find(@chat.id).ask(content)

      ordered = @chat.messages.order(:created_at)
      @assistant_message = ordered.where(role: "assistant").last
      @user_message      = ordered.where(role: "user").last
      @memories          = V3::MemoryStore.new.load_all

      maybe_enqueue_consolidation

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v3_chat_path(@chat) }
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
      return unless user_count.positive? && (user_count % 15).zero?
      V3::ConsolidateMemoriesJob.perform_later(chat_id: @chat.id, boundary_user_count: user_count)
    end
  end
end
```

- [ ] **Step 4: create.turbo_stream view**

`app/views/v3/messages/create.turbo_stream.erb`:

```erb
<%= turbo_stream.append "messages" do %>
  <%= render "v3/chats/message", message: @user_message %>
<% end %>
<%= turbo_stream.append "messages" do %>
  <%= render "v3/chats/message", message: @assistant_message %>
<% end %>
<%= turbo_stream.replace "memories-panel" do %>
  <%= render "v3/memories/panel", memories: @memories %>
<% end %>
```

- [ ] **Step 5: error.turbo_stream view**

`app/views/v3/messages/error.turbo_stream.erb`:

```erb
<%= turbo_stream.append "messages" do %>
  <div class="message assistant error">
    <p>Gemini request failed: <%= @error %>.</p>
  </div>
<% end %>
```

- [ ] **Step 6: Run and confirm pass**

Run: `bin/rails test test/controllers/v3/messages_controller_test.rb`
Expected: PASS (6 tests).

- [ ] **Step 7: Commit**

```bash
git add app/controllers/v3/messages_controller.rb app/views/v3/messages test/controllers/v3/messages_controller_test.rb
git commit -m "feat(v3): MessagesController + enqueue consolidation on 15-boundary"
```

---

## Task 13: `V3::MemoriesController` + memories views + provenance helper

**Files:**
- Create: `app/controllers/v3/memories_controller.rb`
- Create: `app/helpers/v3/memories_helper.rb`
- Create: `app/views/v3/memories/index.html.erb`
- Create: `app/views/v3/memories/_panel.html.erb`
- Create: `app/views/v3/memories/_entry.html.erb`
- Create: `app/views/v3/memories/_drawer.html.erb`
- Create: `app/views/v3/memories/create.turbo_stream.erb`
- Create: `app/views/v3/memories/update.turbo_stream.erb`
- Create: `app/views/v3/memories/destroy.turbo_stream.erb`
- Create: `test/controllers/v3/memories_controller_test.rb`
- Create: `test/helpers/v3/memories_helper_test.rb`

- [ ] **Step 1: Write the failing helper test**

`test/helpers/v3/memories_helper_test.rb`:

```ruby
require "test_helper"

class V3::MemoriesHelperTest < ActionView::TestCase
  include V3::MemoriesHelper

  setup do
    @chat_a = Chat.create!(version: "v3", title: "Chat A")
    @chat_b = Chat.create!(version: "v3", title: "Chat B")
  end

  def memory(**overrides)
    Memory.create!({type_tag: "user", slug: SecureRandom.hex(4), description: "d", body: "b"}.merge(overrides))
  end

  test "Created manually when both FK columns are null" do
    m = memory
    assert_match(/Created manually/i, memory_provenance_label(m))
  end

  test "Created in <A> when only created_by_chat is set and last_updated same chat" do
    m = memory(created_by_chat: @chat_a, last_updated_by_chat: @chat_a)
    label = memory_provenance_label(m)
    assert_match(/Created in/, label)
    assert_match "Chat A", label
    refute_match(/Updated in/, label)
  end

  test "Created in <A> · Updated in <B> when both FK columns point at different live chats" do
    m = memory(created_by_chat: @chat_a, last_updated_by_chat: @chat_b)
    label = memory_provenance_label(m)
    assert_match "Chat A", label
    assert_match "Chat B", label
    assert_match(/Updated in/, label)
  end

  test "Created in <A> · Updated manually when last_updated_by_chat is null after a chat created it" do
    m = memory(created_by_chat: @chat_a, last_updated_by_chat: nil)
    label = memory_provenance_label(m)
    assert_match "Chat A", label
    assert_match(/Updated manually/, label)
  end

  test "Created manually · Updated in <B> when created_by_chat is null but last_updated_by_chat is set" do
    m = memory(created_by_chat: nil, last_updated_by_chat: @chat_b)
    label = memory_provenance_label(m)
    assert_match(/Created manually/, label)
    assert_match "Chat B", label
  end

  test "Source chat deleted when FK is non-null but association is nil" do
    # Simulate an inconsistency: FK populated, but the chat record is gone.
    # `dependent: :nullify` on Chat nulls the FK on a normal destroy, so we
    # can't reproduce this via Chat#destroy — construct an unpersisted Memory
    # with a dangling FK id instead.
    m = Memory.new(type_tag: "user", slug: "x", description: "d", body: "b",
                   created_by_chat_id: 99_999)
    assert_nil m.created_by_chat
    assert_match(/Source chat deleted/, memory_provenance_label(m))
  end
end
```

- [ ] **Step 2: Write the failing controller test**

`test/controllers/v3/memories_controller_test.rb`:

```ruby
require "test_helper"

class V3::MemoriesControllerTest < ActionDispatch::IntegrationTest
  test "index renders all types" do
    Memory.create!(type_tag: "user", slug: "role", description: "Senior engineer", body: "b")
    get v3_memories_path
    assert_response :success
    assert_match "Senior engineer", response.body
    assert_match "user",     response.body
    assert_match "feedback", response.body
  end

  test "create with Turbo Stream format leaves provenance null" do
    post v3_memories_path, params: {type: "user", slug: "role", description: "d", body: "b"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_response :success
    memory = Memory.find_by!(type_tag: "user", slug: "role")
    assert_nil memory.created_by_chat_id
    assert_nil memory.last_updated_by_chat_id
  end

  test "update nullifies last_updated_by_* columns" do
    chat    = Chat.create!(version: "v3")
    message = chat.messages.create!(role: "user", content: "hi")
    memory  = Memory.create!(type_tag: "user", slug: "role", description: "d", body: "b",
                             created_by_chat: chat, created_by_message: message,
                             last_updated_by_chat: chat, last_updated_by_message: message)

    patch v3_memory_path(type: "user", slug: "role"),
          params: {description: "d2", body: "b2"},
          headers: {"Accept" => "text/vnd.turbo-stream.html"}

    memory.reload
    assert_equal "b2", memory.body
    assert_equal chat.id,    memory.created_by_chat_id
    assert_equal message.id, memory.created_by_message_id
    assert_nil memory.last_updated_by_chat_id
    assert_nil memory.last_updated_by_message_id
  end

  test "destroy removes the row" do
    Memory.create!(type_tag: "user", slug: "role", description: "d", body: "b")
    assert_difference -> { Memory.count }, -1 do
      delete v3_memory_path(type: "user", slug: "role"),
             headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "404 on update for missing slug" do
    patch v3_memory_path(type: "user", slug: "missing"),
          params: {description: "d", body: "b"}
    assert_response :not_found
  end
end
```

- [ ] **Step 3: Run and confirm failure**

Run: `bin/rails test test/controllers/v3/memories_controller_test.rb test/helpers/v3/memories_helper_test.rb`
Expected: FAIL (controllers and helper are missing).

- [ ] **Step 4: Helper module**

`app/helpers/v3/memories_helper.rb`:

```ruby
module V3::MemoriesHelper
  def memory_provenance_label(memory)
    created_label = chat_phrase(memory, fk_column: :created_by_chat_id,      association: memory.created_by_chat,      verb: "Created")
    updated_label = chat_phrase(memory, fk_column: :last_updated_by_chat_id, association: memory.last_updated_by_chat, verb: "Updated")

    return "Source chat deleted" if created_label == :source_deleted || updated_label == :source_deleted

    parts = [created_label]
    parts << updated_label unless updated_label == :skip

    parts.compact.join(" · ").html_safe
  end

  private

  def chat_phrase(memory, fk_column:, association:, verb:)
    fk = memory.public_send(fk_column)
    return (verb == "Created" ? "Created manually" : :skip) if fk.nil? && verb == "Created"
    return :skip if fk.nil? && verb == "Updated" && memory.created_by_chat_id.nil?
    return "Updated manually" if fk.nil? && verb == "Updated"

    return :source_deleted if association.nil?

    # For "Updated" in the single-chat case (same chat as created), skip the noise.
    if verb == "Updated" && memory.created_by_chat_id == memory.last_updated_by_chat_id
      return :skip
    end

    title = association.title.presence || "chat ##{association.id}"
    "#{verb} in #{link_to(title, v3_chat_path(association))}"
  end
end
```

- [ ] **Step 5: Memories controller**

`app/controllers/v3/memories_controller.rb`:

```ruby
module V3
  class MemoriesController < ApplicationController
    before_action :resolve_type, only: %i[update destroy create]

    def index
      @memories = V3::MemoryStore.new.load_all
    end

    def create
      store = V3::MemoryStore.new
      type  = params.require(:type)
      result = store.upsert(
        type,
        params.require(:slug),
        description: params.require(:description),
        body:        params.require(:body),
        provenance:  nil
      )
      @memories = store.load_all

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v3_memories_path }
      end
    end

    def update
      store = V3::MemoryStore.new
      memory = store.find(@type, params[:slug])
      return head :not_found unless memory

      memory.update!(
        description: params.require(:description),
        body:        params.require(:body),
        last_updated_by_chat_id:    nil,
        last_updated_by_message_id: nil
      )
      @memories = store.load_all

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v3_memories_path }
      end
    end

    def destroy
      store = V3::MemoryStore.new
      return head :not_found unless store.delete(@type, params[:slug])
      @memories = store.load_all

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v3_memories_path }
      end
    end

    private

    def resolve_type
      type = (params[:type] || params.dig(:memory, :type)).to_s
      head :bad_request and return unless Memory::TYPES.include?(type)
      @type = type
    end
  end
end
```

- [ ] **Step 6: Memories index view**

`app/views/v3/memories/index.html.erb`:

```erb
<section class="chats-list"><em>Memories</em></section>
<section class="chat-thread">
  <%= render "v3/memories/panel", memories: @memories %>
</section>
<aside class="memories-panel"></aside>
```

- [ ] **Step 7: Panel partial**

`app/views/v3/memories/_panel.html.erb`:

```erb
<section id="memories-panel" data-controller="memory-drawer">
  <% Memory::TYPES.each do |type| %>
    <details open>
      <summary><strong><%= type.capitalize %></strong></summary>
      <% Array(memories[type.to_sym]).each do |entry| %>
        <%= render "v3/memories/entry", type: type, entry: entry %>
      <% end %>
      <%= render "v3/memories/drawer", type: type, entry: nil %>
      <button type="button" data-action="memory-drawer#openNew" data-type="<%= type %>">+ New</button>
    </details>
  <% end %>
</section>
```

- [ ] **Step 8: Entry partial (with provenance)**

`app/views/v3/memories/_entry.html.erb`:

```erb
<article class="memory-entry" data-action="click->memory-drawer#open"
         data-type="<%= type %>" data-slug="<%= entry.slug %>"
         data-description="<%= entry.description %>" data-body="<%= entry.body %>">
  <strong><%= entry.slug %></strong>
  <p><%= entry.description %></p>
  <div class="memory-provenance"><%= memory_provenance_label(entry) %></div>
</article>
```

- [ ] **Step 9: Drawer partial**

`app/views/v3/memories/_drawer.html.erb`:

```erb
<aside class="drawer" hidden data-memory-drawer-target="drawer">
  <%= form_with url: v3_memories_path, method: :post, data: { memory_drawer_target: "form" } do |f| %>
    <%= f.hidden_field :type, data: { memory_drawer_target: "typeField" } %>
    <%= f.label :slug %><%= f.text_field :slug, data: { memory_drawer_target: "slugField" } %>
    <%= f.label :description %><%= f.text_field :description, data: { memory_drawer_target: "descField" } %>
    <%= f.label :body %><%= f.text_area :body, data: { memory_drawer_target: "bodyField" } %>
    <%= f.submit "Save" %>
    <button type="button" data-action="memory-drawer#close">Cancel</button>
    <button type="button" data-action="memory-drawer#deleteEntry">Delete</button>
  <% end %>
</aside>
```

- [ ] **Step 10: Turbo Stream response views**

`app/views/v3/memories/create.turbo_stream.erb`:

```erb
<%= turbo_stream.replace "memories-panel" do %>
  <%= render "v3/memories/panel", memories: @memories %>
<% end %>
```

`app/views/v3/memories/update.turbo_stream.erb` — identical contents.

`app/views/v3/memories/destroy.turbo_stream.erb` — identical contents.

- [ ] **Step 11: Run and confirm pass**

Run: `bin/rails test test/controllers/v3/memories_controller_test.rb test/helpers/v3/memories_helper_test.rb`
Expected: PASS (helper: 6 tests, controller: 5 tests).

- [ ] **Step 12: Commit**

```bash
git add app/controllers/v3/memories_controller.rb app/helpers/v3 app/views/v3/memories test/controllers/v3/memories_controller_test.rb test/helpers/v3
git commit -m "feat(v3): MemoriesController + panel/entry/drawer views + provenance helper"
```

---

## Task 14: Golden-path system test

**Files:**
- Create: `test/system/v3/chat_flow_test.rb`

- [ ] **Step 1: Write the failing test**

`test/system/v3/chat_flow_test.rb`:

```ruby
require "application_system_test_case"

class V3::ChatFlowTest < ApplicationSystemTestCase
  teardown do
    RubyLLMStub.reset!(V3::ChatAgent)
    RubyLLMStub.reset_consolidation!(V3::ConsolidationAgent)
  end

  test "inline save writes provenance and renders the caption with a chat link" do
    RubyLLMStub.script(V3::ChatAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "user", slug: "role",
                  description: "Senior Ruby engineer", body: "Works at CM42."
      t.reply "Got it — saved that to your user memories."
    end

    visit "/v3/chats"
    click_button "New chat"

    fill_in "content", with: "Hi, I'm a senior Ruby engineer at CM42."
    click_button "Send"

    assert_selector ".message.user",      text: "Hi, I'm a senior Ruby engineer at CM42."
    assert_selector ".message.assistant", text: "Got it — saved that to your user memories."
    assert_selector ".memory-entry",      text: "role"
    assert_selector ".memory-provenance", text: "Created in"
  end

  test "consolidation chip appears after the 15th user message" do
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }
    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "project", slug: "v3",
                  description: "Ship V3", body: "Moving memory to DB."
    end

    visit "/v3/chats"
    click_button "New chat"

    perform_enqueued_jobs do
      15.times do |i|
        fill_in "content", with: "message #{i + 1}"
        click_button "Send"
      end
    end

    assert_selector ".consolidation-chip", text: "Memory consolidated at message 15"
    assert_selector ".memory-entry",       text: "v3"
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test:system test/system/v3/chat_flow_test.rb`
Expected: FAIL if any of the previous tasks are incomplete; PASS once all prior tasks are green.

- [ ] **Step 3: If anything is red, fix the failing layer (not this test)**

The system test is the acceptance gate for the end-to-end flow. If a previous task has a subtle bug (e.g., chip partial not broadcast-rendered), fix it in that task's file, re-run the system test.

- [ ] **Step 4: Commit**

```bash
git add test/system/v3/chat_flow_test.rb
git commit -m "test(v3): golden-path system test — inline save + consolidation"
```

---

## Task 15: Full test run + tag `v3.0.0`

**Files:**
- No code changes. Verification only.

- [ ] **Step 1: Run the full suite**

Run: `bin/rails test && bin/rails test:system`
Expected: all V1, V2, V3 tests pass. No regressions.

- [ ] **Step 2: Manual smoke**

Run the app locally (`bin/dev` or `bin/rails server`), navigate to `/v3/chats`, create a chat, send 15 messages with a real Gemini key, and verify the consolidation chip and provenance caption appear as expected. If you don't have a Gemini key handy, skip this step — the test suite is the ship gate.

- [ ] **Step 3: Tag the release**

```bash
git tag -a v3.0.0 -m "Memory Bank V3 — DB-backed storage with provenance"
```

(Push the tag only when explicitly asked.)

---

## Self-review

- [x] **Spec §1 (purpose)** — Covered by Tasks 1 (table + model) and 3 (store). V3 is additive; untouched V1/V2.
- [x] **Spec §4 (high-level architecture)** — `Memory`, `V3::MemoryStore`, `V3::Tools::*`, `V3::ChatAgent`, `V3::ConsolidationAgent`, `V3::ConsolidateMemoriesJob` implemented in Tasks 1–9. Controllers and views in Tasks 10–13.
- [x] **Spec §5 (data model)** — `memories` table + provenance FKs (Task 1); `Memory` AR (Task 1); Chat/Message cascade with `dependent: :nullify` (Task 2).
- [x] **Spec §6.1 (`V3::MemoryStore`)** — Task 3. Public API matches spec; `RecordNotUnique` retry included.
- [x] **Spec §6.2 (`V3::Tools::SaveMemory`)** — Task 4. All compression rules, provenance lambda, similarity short-circuit leaving `last_updated_*` untouched.
- [x] **Spec §6.3 (`V3::Tools::DeleteMemory`)** — Task 5.
- [x] **Spec §6.4 (`V3::ChatAgent`)** — Task 6. Provenance lambda uses runtime `chat`.
- [x] **Spec §6.5 (`V3::ConsolidationAgent`)** — Task 7. Positional window slicing (`offset(boundary - 15)`), touched-memories query in place.
- [x] **Spec §6.6 (`V3::ConsolidateMemoriesJob`)** — Task 9. Idempotency, error path, broadcasts, boundary message provenance.
- [x] **Spec §6.7 (`V3::MessagesController#create`)** — Task 12. Enqueue on multiples of 15.
- [x] **Spec §6.8 (V3 manual CRUD + `last_updated_*` nullify on PATCH)** — Task 13. Controller explicitly nulls `last_updated_by_*` on update.
- [x] **Spec §7 (routes)** — Task 10.
- [x] **Spec §8 (UI: timeline merge + chip + provenance caption + live update)** — Tasks 11 (timeline, chip), 13 (provenance caption via helper).
- [x] **Spec §9.1 (concurrent writes)** — Task 3 retry path + unique index from migration.
- [x] **Spec §9.2 (chat/message delete cascade)** — Task 2.
- [x] **Spec §9.3 (UI delete vs consolidation race)** — accepted behavior; no code required.
- [x] **Spec §9.4–9.8 (LLM failure / tool failure / enqueue race / chat deleted / Gemini key)** — Task 9 for LLM; Task 12 for enqueue; chat-deleted covered in the job's first `find_by`; Gemini key untouched from V1/V2.
- [x] **Spec §10 (testing)** — distributed across every task; golden-path system test in Task 14.
- [x] **Spec §11 (configuration)** — nothing new required, per spec.
- [x] **Spec §12 (deferred to V4)** — not in scope.
- [x] **Spec §13 (glossary)** — no code needed.
