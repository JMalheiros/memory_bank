# Memory Bank V1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build V1 of the Memory Bank: a single-user Rails app where the user chats with Gemini (via RubyLLM) and the LLM decides what to remember via `save_memory` / `delete_memory` tool calls, storing memories as Markdown files grouped into four fixed types (user / feedback / project / reference).

**Architecture:** Rails 8.1 + Hotwire. A `V1::ChatAgent` (subclass of `RubyLLM::Agent`) handles LLM dialogue; tool classes delegate to `V1::MemoryStore` which owns the four Markdown files under `storage/memory/`. Chat history persists to SQLite via RubyLLM's `acts_as_chat`. V1 routes live under `/v1/…` so future versions can mount side-by-side.

**Tech Stack:** Ruby 4.0.1, Rails 8.1.3, SQLite (via `solid_*`), RubyLLM 1.7+, Gemini 2.5 Flash, Hotwire (Turbo + Stimulus), Propshaft, Minitest, Capybara.

**Spec:** `docs/superpowers/specs/2026-04-22-memory-bank-v1-design.md`

**Implementation guidance:**
- Tests first. Every task that adds behavior has a failing test before implementation.
- Commit after each task. Keep commits small.
- Do not hit the real Gemini API in tests — always go through the stub in `test/support/ruby_llm_stub.rb` (introduced in Task 15).
- The spec flags Gemini-streaming-with-tool-calls as risky. This plan ships **non-streaming** in V1; the assistant reply renders after completion. Streaming can be layered on in V1.1.

---

## Task 1: Add RubyLLM gem

**Files:**
- Modify: `Gemfile`
- Modify: `Gemfile.lock` (via `bundle`)

- [ ] **Step 1: Edit Gemfile**

Add after the `gem "image_processing"` line:

```ruby
# LLM interface for chat + tool calling
gem "ruby_llm", "~> 1.7"
gem "ruby_llm-schema", "~> 0.2"
```

- [ ] **Step 2: Install**

Run: `bundle install`
Expected: `ruby_llm` and `ruby_llm-schema` resolve without conflict.

- [ ] **Step 3: Commit**

```bash
git add Gemfile Gemfile.lock
git commit -m "chore: add ruby_llm gem"
```

---

## Task 2: Run RubyLLM install generator

**Files (all created by the generator):**
- Create: `db/migrate/*_create_chats.rb`, `*_create_messages.rb`, `*_create_tool_calls.rb`, `*_create_models.rb`
- Create: `app/models/chat.rb`, `message.rb`, `tool_call.rb`, `model.rb`
- Create: `config/initializers/ruby_llm.rb` (we'll replace its contents in Task 3)

- [ ] **Step 1: Run the generator**

Run: `bin/rails generate ruby_llm:install`
Expected: Creates migrations and model files listed above. Prints instructions about credentials.

- [ ] **Step 2: Run migrations**

Run: `bin/rails db:migrate`
Expected: All four tables created in `db/development.sqlite3`.

- [ ] **Step 3: Sanity check models**

Run: `bin/rails runner 'puts Chat.new.respond_to?(:ask)'`
Expected: `true` (confirms `acts_as_chat` is wired).

- [ ] **Step 4: Commit**

```bash
git add -A
git commit -m "feat: install ruby_llm generator — chat/message/tool_call/model tables"
```

---

## Task 3: Configure RubyLLM with Gemini and validate credentials

**Files:**
- Modify: `config/initializers/ruby_llm.rb`
- Create: `test/initializers/ruby_llm_config_test.rb`
- Document: user must run `bin/rails credentials:edit` and add `gemini: { api_key: "..." }`.

- [ ] **Step 1: Write a failing test**

`test/initializers/ruby_llm_config_test.rb`:

```ruby
require "test_helper"

class RubyLLMConfigTest < ActiveSupport::TestCase
  test "configures default provider to gemini" do
    assert_equal :gemini, RubyLLM.config.default_provider
  end

  test "logs warning when gemini api key is missing" do
    Rails.application.credentials.stubs(:dig).with(:gemini, :api_key).returns(nil)
    output = capture_log { load Rails.root.join("config/initializers/ruby_llm.rb") }
    assert_match(/gemini api key not configured/i, output)
  end

  private

  def capture_log
    io = StringIO.new
    prior = Rails.logger
    Rails.logger = Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = prior
  end
end
```

Add `mocha` for stubbing:

```ruby
# Gemfile (test group)
gem "mocha"
```

Then `bundle install`.

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/initializers/ruby_llm_config_test.rb`
Expected: FAIL (initializer still has the generator's default contents).

- [ ] **Step 3: Replace initializer with Gemini config**

`config/initializers/ruby_llm.rb`:

```ruby
RubyLLM.configure do |config|
  api_key = Rails.application.credentials.dig(:gemini, :api_key)
  if api_key.blank?
    Rails.logger.warn(
      "[ruby_llm] Gemini API key not configured. " \
      "V1 chat will fail until you run `bin/rails credentials:edit` " \
      "and add gemini.api_key."
    )
  end
  config.gemini_api_key   = api_key
  config.default_provider = :gemini
  config.default_model    = "gemini-2.5-flash"
end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/initializers/ruby_llm_config_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Gemfile Gemfile.lock config/initializers/ruby_llm.rb test/initializers/ruby_llm_config_test.rb
git commit -m "feat: configure RubyLLM with Gemini, warn on missing key"
```

---

## Task 4: Migration — add `version` and `title` to `chats`

**Files:**
- Create: `db/migrate/YYYYMMDDHHMMSS_add_v1_fields_to_chats.rb`
- Create: `test/models/chat_test.rb`

- [ ] **Step 1: Write a failing model test**

`test/models/chat_test.rb`:

```ruby
require "test_helper"

class ChatTest < ActiveSupport::TestCase
  test "new chat defaults version to v1" do
    chat = Chat.new
    assert_equal "v1", chat.version
  end

  test "title is nullable" do
    chat = Chat.new
    assert_nil chat.title
    chat.title = "Hello"
    assert_equal "Hello", chat.title
  end

  test "version is indexed" do
    indexes = ActiveRecord::Base.connection.indexes(:chats)
    assert indexes.any? { |i| i.columns == ["version"] }, "expected index on chats.version"
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/models/chat_test.rb`
Expected: FAIL (`undefined method 'version'`).

- [ ] **Step 3: Generate migration**

Run: `bin/rails generate migration AddV1FieldsToChats version:string title:string`
Then edit the generated file under `db/migrate/` so it looks like:

```ruby
class AddV1FieldsToChats < ActiveRecord::Migration[8.1]
  def change
    add_column :chats, :version, :string, null: false, default: "v1"
    add_index  :chats, :version
    add_column :chats, :title, :string
  end
end
```

- [ ] **Step 4: Migrate**

Run: `bin/rails db:migrate`
Expected: Columns added.

- [ ] **Step 5: Run tests**

Run: `bin/rails test test/models/chat_test.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add db/migrate/*_add_v1_fields_to_chats.rb db/schema.rb test/models/chat_test.rb
git commit -m "feat(v1): add version + title to chats"
```

---

## Task 5: Memory root config and `.gitignore`

**Files:**
- Modify: `config/application.rb`
- Modify: `.gitignore`
- Create: `storage/memory/.keep`
- Create: `test/configuration_test.rb`

- [ ] **Step 1: Write a failing test**

`test/configuration_test.rb`:

```ruby
require "test_helper"

class ConfigurationTest < ActiveSupport::TestCase
  test "memory bank v1 root defaults to storage/memory" do
    expected = Rails.root.join("storage/memory")
    assert_equal expected, Rails.configuration.x.memory_bank.v1_root
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/configuration_test.rb`
Expected: FAIL (`undefined method` or nil).

- [ ] **Step 3: Configure**

Edit `config/application.rb`, inside `class Application < Rails::Application` and after `config.load_defaults`:

```ruby
config.x.memory_bank.v1_root = Rails.root.join("storage/memory")
```

- [ ] **Step 4: Ensure storage dir exists in the repo**

Run: `mkdir -p storage/memory && touch storage/memory/.keep`

- [ ] **Step 5: Update .gitignore**

Append to `.gitignore`:

```
# Per-machine memory contents (keep the dir via .keep)
/storage/memory/*.md
```

- [ ] **Step 6: Run test**

Run: `bin/rails test test/configuration_test.rb`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add config/application.rb .gitignore storage/memory/.keep test/configuration_test.rb
git commit -m "feat(v1): configure memory storage root and gitignore"
```

---

## Task 6: `V1::MemoryEntry` value object

**Files:**
- Create: `app/services/v1/memory_entry.rb`
- Create: `test/services/v1/memory_entry_test.rb`

- [ ] **Step 1: Write the failing test**

`test/services/v1/memory_entry_test.rb`:

```ruby
require "test_helper"

class V1::MemoryEntryTest < ActiveSupport::TestCase
  test "exposes slug, description, body, saved_at, updated_at" do
    entry = V1::MemoryEntry.new(
      slug: "role",
      description: "Senior Ruby engineer",
      body: "Works at Codeminer42",
      saved_at: Time.utc(2026, 4, 22, 14, 53),
      updated_at: nil
    )
    assert_equal "role", entry.slug
    assert_equal "Senior Ruby engineer", entry.description
    assert_equal "Works at Codeminer42", entry.body
    assert_equal Time.utc(2026, 4, 22, 14, 53), entry.saved_at
    assert_nil entry.updated_at
  end

  test "equality by slug and body content" do
    a = V1::MemoryEntry.new(slug: "x", description: "d", body: "b", saved_at: Time.utc(2026, 1, 1))
    b = V1::MemoryEntry.new(slug: "x", description: "d", body: "b", saved_at: Time.utc(2026, 1, 1))
    assert_equal a, b
  end
end
```

- [ ] **Step 2: Run and confirm failure**

Run: `bin/rails test test/services/v1/memory_entry_test.rb`
Expected: FAIL (`uninitialized constant V1::MemoryEntry`).

- [ ] **Step 3: Implement**

`app/services/v1/memory_entry.rb`:

```ruby
module V1
  MemoryEntry = Data.define(:slug, :description, :body, :saved_at, :updated_at) do
    def self.new(slug:, description:, body:, saved_at:, updated_at: nil)
      super(slug: slug, description: description, body: body,
            saved_at: saved_at, updated_at: updated_at)
    end
  end
end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/services/v1/memory_entry_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/services/v1/memory_entry.rb test/services/v1/memory_entry_test.rb
git commit -m "feat(v1): add MemoryEntry value object"
```

---

## Task 7: `V1::MemoryStore` — types, paths, file headers

**Files:**
- Create: `app/services/v1/memory_store.rb`
- Create: `test/services/v1/memory_store_test.rb`
- Create: `test/support/memory_store_helper.rb`

- [ ] **Step 1: Write the helper**

`test/support/memory_store_helper.rb`:

```ruby
module MemoryStoreHelper
  def with_tmp_memory_root(&block)
    Dir.mktmpdir("v1-memory-") do |dir|
      prior = Rails.configuration.x.memory_bank.v1_root
      Rails.configuration.x.memory_bank.v1_root = Pathname.new(dir)
      block.call(Pathname.new(dir))
    ensure
      Rails.configuration.x.memory_bank.v1_root = prior
    end
  end
end
```

Require it in `test/test_helper.rb` by adding after `require "rails/test_help"`:

```ruby
Dir[Rails.root.join("test/support/**/*.rb")].each { |f| require f }
```

- [ ] **Step 2: Write the failing test**

`test/services/v1/memory_store_test.rb`:

```ruby
require "test_helper"

class V1::MemoryStoreTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "knows the four types" do
    assert_equal %i[user feedback project reference], V1::MemoryStore::TYPES
  end

  test "returns absolute file path for a type" do
    with_tmp_memory_root do |root|
      store = V1::MemoryStore.new
      assert_equal root.join("user.md"), store.path_for(:user)
    end
  end

  test "path_for rejects unknown type" do
    store = V1::MemoryStore.new
    assert_raises(ArgumentError) { store.path_for(:nope) }
  end

  test "list returns [] when file does not exist" do
    with_tmp_memory_root do
      assert_equal [], V1::MemoryStore.new.list(:user)
    end
  end
end
```

- [ ] **Step 3: Confirm failure**

Run: `bin/rails test test/services/v1/memory_store_test.rb`
Expected: FAIL (`uninitialized constant V1::MemoryStore`).

- [ ] **Step 4: Implement the skeleton**

`app/services/v1/memory_store.rb`:

```ruby
module V1
  class MemoryStore
    TYPES = %i[user feedback project reference].freeze

    HEADERS = {
      user:      "# User memories\n\nWho the user is — role, goals, skills, responsibilities.\n",
      feedback:  "# Feedback memories\n\nHow the user wants to collaborate.\n",
      project:   "# Project memories\n\nOngoing work, initiatives, deadlines, people.\n",
      reference: "# Reference memories\n\nPointers to external systems and docs.\n"
    }.freeze

    def initialize(root: Rails.configuration.x.memory_bank.v1_root)
      @root = Pathname.new(root)
    end

    def path_for(type)
      raise ArgumentError, "unknown type: #{type.inspect}" unless TYPES.include?(type)
      @root.join("#{type}.md")
    end

    def list(type)
      path = path_for(type)
      return [] unless path.exist?
      parse(path.read)
    end

    private

    def parse(_raw)
      []  # Real parser arrives in Task 8
    end
  end
end
```

- [ ] **Step 5: Run tests**

Run: `bin/rails test test/services/v1/memory_store_test.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/services/v1/memory_store.rb test/services/v1/memory_store_test.rb test/support/memory_store_helper.rb test/test_helper.rb
git commit -m "feat(v1): MemoryStore skeleton with typed file paths"
```

---

## Task 8: `V1::MemoryStore` — parse existing files (`list`, `find`)

**Files:**
- Modify: `app/services/v1/memory_store.rb`
- Modify: `test/services/v1/memory_store_test.rb`

- [ ] **Step 1: Add failing tests**

Append inside `V1::MemoryStoreTest`:

```ruby
  test "parses a file with two entries" do
    with_tmp_memory_root do |root|
      root.join("user.md").write(<<~MD)
        # User memories

        Who the user is.

        ## role

        - **Description:** Senior Ruby engineer
        - **Saved:** 2026-04-22T14:53:00Z

        Works at Codeminer42. Deep Rails expertise.

        ## interests

        - **Description:** Hobbies and interests
        - **Saved:** 2026-04-22T15:00:00Z
        - **Updated:** 2026-04-22T15:10:00Z

        Enjoys climbing and coffee.
      MD

      entries = V1::MemoryStore.new.list(:user)
      assert_equal %w[role interests], entries.map(&:slug)

      role = entries.first
      assert_equal "Senior Ruby engineer", role.description
      assert_equal "Works at Codeminer42. Deep Rails expertise.", role.body.strip
      assert_equal Time.utc(2026, 4, 22, 14, 53), role.saved_at
      assert_nil role.updated_at

      interests = entries.last
      assert_equal Time.utc(2026, 4, 22, 15, 10), interests.updated_at
    end
  end

  test "find returns entry by slug or nil" do
    with_tmp_memory_root do |root|
      root.join("feedback.md").write(<<~MD)
        # Feedback

        ## terse

        - **Description:** Likes short answers
        - **Saved:** 2026-04-22T14:53:00Z

        No trailing summaries.
      MD
      store = V1::MemoryStore.new
      assert_equal "terse", store.find(:feedback, "terse").slug
      assert_nil store.find(:feedback, "missing")
    end
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/services/v1/memory_store_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement the parser**

Replace `parse` and add `find`:

```ruby
    def find(type, slug)
      list(type).find { |e| e.slug == slug }
    end

    private

    ENTRY_REGEX = /\A\s*-\s+\*\*Description:\*\*\s*(?<desc>.+?)\s*$\s*-\s+\*\*Saved:\*\*\s*(?<saved>\S+)\s*$(?:\s*-\s+\*\*Updated:\*\*\s*(?<updated>\S+)\s*$)?/m

    def parse(raw)
      # Split on lines that begin with "## " (the section headers). The body
      # preceding the first "## " is the file header and is discarded.
      chunks = raw.split(/^##\s+/m)
      return [] if chunks.length <= 1

      entries = []
      seen = Set.new

      chunks[1..].each do |chunk|
        slug, rest = chunk.split("\n", 2)
        slug = slug.to_s.strip
        next if slug.empty?

        if seen.include?(slug)
          Rails.logger.warn("[V1::MemoryStore] duplicate slug #{slug.inspect}; keeping first")
          next
        end

        match = ENTRY_REGEX.match(rest.to_s)
        unless match
          Rails.logger.warn("[V1::MemoryStore] malformed entry for slug #{slug.inspect}; skipping")
          next
        end

        body = rest.to_s.sub(ENTRY_REGEX, "").strip
        entries << MemoryEntry.new(
          slug: slug,
          description: match[:desc],
          body: body,
          saved_at: Time.iso8601(match[:saved]),
          updated_at: match[:updated] && Time.iso8601(match[:updated])
        )
        seen << slug
      end

      entries
    end
```

At the top of the file add `require "set"` (above `module V1`).

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/services/v1/memory_store_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/services/v1/memory_store.rb test/services/v1/memory_store_test.rb
git commit -m "feat(v1): MemoryStore#list/#find with defensive parser"
```

---

## Task 9: `V1::MemoryStore#upsert` (atomic write)

**Files:**
- Modify: `app/services/v1/memory_store.rb`
- Modify: `test/services/v1/memory_store_test.rb`

- [ ] **Step 1: Add failing tests**

Append:

```ruby
  test "upsert appends a new entry when slug is new" do
    with_tmp_memory_root do |root|
      store = V1::MemoryStore.new
      freeze_time = Time.utc(2026, 4, 22, 14, 53)
      Time.stub :current, freeze_time do
        entry = store.upsert(:user, "role",
                             description: "Senior Ruby engineer",
                             body: "Works at Codeminer42.")
        assert_equal "role", entry.slug
        assert_equal freeze_time, entry.saved_at
        assert_nil entry.updated_at
      end

      raw = root.join("user.md").read
      assert_includes raw, "# User memories"
      assert_includes raw, "## role"
      assert_includes raw, "- **Saved:** 2026-04-22T14:53:00Z"
      assert_includes raw, "Works at Codeminer42."
    end
  end

  test "upsert replaces body and bumps updated when slug exists" do
    with_tmp_memory_root do
      store = V1::MemoryStore.new
      Time.stub :current, Time.utc(2026, 4, 22, 14, 53) do
        store.upsert(:user, "role", description: "Senior", body: "Old.")
      end
      Time.stub :current, Time.utc(2026, 4, 22, 15, 10) do
        entry = store.upsert(:user, "role", description: "Senior engineer", body: "New.")
        assert_equal Time.utc(2026, 4, 22, 14, 53), entry.saved_at
        assert_equal Time.utc(2026, 4, 22, 15, 10), entry.updated_at
      end

      entries = store.list(:user)
      assert_equal 1, entries.size
      assert_equal "New.", entries.first.body.strip
      assert_equal "Senior engineer", entries.first.description
    end
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/services/v1/memory_store_test.rb -n /upsert/`
Expected: FAIL.

- [ ] **Step 3: Implement**

Add to `MemoryStore` (public), above `private`:

```ruby
    def upsert(type, slug, description:, body:)
      entries = list(type)
      now     = Time.current.utc
      index   = entries.index { |e| e.slug == slug }

      if index
        existing = entries[index]
        entries[index] = MemoryEntry.new(
          slug: slug,
          description: description,
          body: body,
          saved_at: existing.saved_at,
          updated_at: now
        )
      else
        entries << MemoryEntry.new(
          slug: slug,
          description: description,
          body: body,
          saved_at: now,
          updated_at: nil
        )
      end

      write(type, entries)
      entries.find { |e| e.slug == slug }
    end

    private

    def write(type, entries)
      path = path_for(type)
      FileUtils.mkdir_p(path.dirname)
      content = HEADERS.fetch(type).dup + "\n" + entries.map { |e| render(e) }.join("\n")
      File.atomic_write(path.to_s) { |f| f.write(content) }
    end

    def render(entry)
      lines = ["## #{entry.slug}", "",
               "- **Description:** #{entry.description}",
               "- **Saved:** #{entry.saved_at.utc.iso8601}"]
      lines << "- **Updated:** #{entry.updated_at.utc.iso8601}" if entry.updated_at
      lines << "" << entry.body.strip << ""
      lines.join("\n")
    end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/services/v1/memory_store_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/services/v1/memory_store.rb test/services/v1/memory_store_test.rb
git commit -m "feat(v1): MemoryStore#upsert with atomic write"
```

---

## Task 10: `V1::MemoryStore#delete`

**Files:**
- Modify: `app/services/v1/memory_store.rb`
- Modify: `test/services/v1/memory_store_test.rb`

- [ ] **Step 1: Add failing tests**

Append:

```ruby
  test "delete removes an existing entry and returns true" do
    with_tmp_memory_root do
      store = V1::MemoryStore.new
      store.upsert(:user, "role", description: "x", body: "y")
      store.upsert(:user, "interests", description: "a", body: "b")
      assert store.delete(:user, "role")
      assert_equal ["interests"], store.list(:user).map(&:slug)
    end
  end

  test "delete returns false when slug is missing" do
    with_tmp_memory_root do
      refute V1::MemoryStore.new.delete(:user, "ghost")
    end
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/services/v1/memory_store_test.rb -n /delete/`
Expected: FAIL.

- [ ] **Step 3: Implement**

Add to `MemoryStore`:

```ruby
    def delete(type, slug)
      entries = list(type)
      before  = entries.size
      entries = entries.reject { |e| e.slug == slug }
      return false if entries.size == before
      write(type, entries)
      true
    end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/services/v1/memory_store_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/services/v1/memory_store.rb test/services/v1/memory_store_test.rb
git commit -m "feat(v1): MemoryStore#delete"
```

---

## Task 11: `V1::MemoryStore#render_for_prompt` and `#load_all`

**Files:**
- Modify: `app/services/v1/memory_store.rb`
- Modify: `test/services/v1/memory_store_test.rb`

- [ ] **Step 1: Add failing tests**

Append:

```ruby
  test "load_all returns hash keyed by type" do
    with_tmp_memory_root do
      store = V1::MemoryStore.new
      store.upsert(:user, "role", description: "r", body: "b")
      all = store.load_all
      assert_equal V1::MemoryStore::TYPES, all.keys
      assert_equal 1, all[:user].size
      assert_equal [], all[:feedback]
    end
  end

  test "render_for_prompt emits sections with slug, description, body" do
    with_tmp_memory_root do
      store = V1::MemoryStore.new
      store.upsert(:user, "role", description: "Senior Ruby engineer", body: "Works at CM42.")
      rendered = store.render_for_prompt

      assert_includes rendered, "## user"
      assert_includes rendered, "### role"
      assert_includes rendered, "Senior Ruby engineer"
      assert_includes rendered, "Works at CM42."
      assert_includes rendered, "## feedback"
      assert_includes rendered, "_(none)_"
    end
  end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/services/v1/memory_store_test.rb -n /load_all|render_for_prompt/`
Expected: FAIL.

- [ ] **Step 3: Implement**

Add to `MemoryStore`:

```ruby
    def load_all
      TYPES.to_h { |t| [t, list(t)] }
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
            lines << e.body.strip
            lines << ""
          end
        end
        lines << ""
      end
      lines.join("\n").rstrip + "\n"
    end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/services/v1/memory_store_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/services/v1/memory_store.rb test/services/v1/memory_store_test.rb
git commit -m "feat(v1): MemoryStore#load_all and #render_for_prompt"
```

---

## Task 12: Defensive parser — duplicate slug and malformed block

**Files:**
- Modify: `test/services/v1/memory_store_test.rb`

This behavior was already implemented in Task 8; this task locks it in with explicit tests.

- [ ] **Step 1: Add tests**

Append:

```ruby
  test "parser keeps first of duplicated slugs and logs a warning" do
    with_tmp_memory_root do |root|
      root.join("user.md").write(<<~MD)
        # User memories

        ## role

        - **Description:** First
        - **Saved:** 2026-04-22T14:53:00Z

        First body.

        ## role

        - **Description:** Second
        - **Saved:** 2026-04-22T15:00:00Z

        Second body.
      MD

      warnings = []
      Rails.logger.stub :warn, ->(msg) { warnings << msg } do
        entries = V1::MemoryStore.new.list(:user)
        assert_equal 1, entries.size
        assert_equal "First", entries.first.description
      end
      assert warnings.any? { |w| w.include?("duplicate slug") }, "expected duplicate-slug warning"
    end
  end

  test "parser skips malformed block and keeps the rest" do
    with_tmp_memory_root do |root|
      root.join("user.md").write(<<~MD)
        # User memories

        ## broken

        not a valid metadata block.

        ## ok

        - **Description:** Fine
        - **Saved:** 2026-04-22T14:53:00Z

        Body.
      MD

      entries = V1::MemoryStore.new.list(:user)
      assert_equal ["ok"], entries.map(&:slug)
    end
  end
```

- [ ] **Step 2: Run**

Run: `bin/rails test test/services/v1/memory_store_test.rb -n /duplicat|malformed/`
Expected: PASS.

- [ ] **Step 3: Commit**

```bash
git add test/services/v1/memory_store_test.rb
git commit -m "test(v1): cover duplicate-slug and malformed-entry handling"
```

---

## Task 13: `V1::Tools::SaveMemory`

**Files:**
- Create: `app/tools/v1/save_memory.rb`
- Create: `test/tools/v1/save_memory_test.rb`

- [ ] **Step 1: Consult RubyLLM tool DSL**

Before writing code, skim the RubyLLM tools documentation (the gem's `README.md` / `lib/ruby_llm/tool.rb`) to confirm the exact class-level DSL: `description`, `param`, `execute`. The signature below follows RubyLLM 1.7 conventions. If the gem's API differs, adjust the DSL calls but keep the tool's public contract (name, params, return value) identical.

- [ ] **Step 2: Write failing tests**

`test/tools/v1/save_memory_test.rb`:

```ruby
require "test_helper"

class V1::Tools::SaveMemoryTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "creates a new entry and returns {ok: true, created: true}" do
    with_tmp_memory_root do
      result = V1::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "Senior Ruby engineer", body: "Works at CM42."
      )
      assert_equal({ok: true, type: "user", slug: "role", created: true}, result)
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
    end
  end

  test "updates when slug already exists" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "old", body: "old body")
      result = V1::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "new", body: "new body"
      )
      assert_equal({ok: true, type: "user", slug: "role", created: false}, result)
      assert_equal "new body", V1::MemoryStore.new.find(:user, "role").body.strip
    end
  end

  test "rejects unknown type" do
    with_tmp_memory_root do
      result = V1::Tools::SaveMemory.new.execute(
        type: "nope", slug: "x", description: "d", body: "b"
      )
      refute result[:ok]
      assert_match(/unknown type/i, result[:error])
    end
  end

  test "rejects slug longer than 64 chars" do
    with_tmp_memory_root do
      result = V1::Tools::SaveMemory.new.execute(
        type: "user", slug: "x" * 65, description: "d", body: "b"
      )
      refute result[:ok]
      assert_match(/slug/i, result[:error])
    end
  end

  test "rejects missing fields" do
    with_tmp_memory_root do
      result = V1::Tools::SaveMemory.new.execute(
        type: "user", slug: "role", description: "", body: "hello"
      )
      refute result[:ok]
      assert_match(/description/i, result[:error])
    end
  end
end
```

- [ ] **Step 3: Confirm failure**

Run: `bin/rails test test/tools/v1/save_memory_test.rb`
Expected: FAIL (`uninitialized constant`).

- [ ] **Step 4: Implement**

`app/tools/v1/save_memory.rb`:

```ruby
module V1
  module Tools
    class SaveMemory < RubyLLM::Tool
      description <<~DESC
        Save a memory so it persists across future chats. Use when the user
        reveals a durable fact (who they are, what they prefer, an ongoing
        project, or a reference to an external resource). Pick the most
        specific type. Choose a short stable slug; reusing a slug updates
        the existing entry.
      DESC

      param :type,        type: :string, desc: "One of: user, feedback, project, reference"
      param :slug,        type: :string, desc: "Short stable id within the type, 1-64 chars"
      param :description, type: :string, desc: "One-line hook for future retrieval (<= 140 chars)"
      param :body,        type: :string, desc: "The full memory content, Markdown allowed"

      def execute(type:, slug:, description:, body:)
        type_sym = type.to_s.to_sym
        return err("unknown type: #{type.inspect}") unless V1::MemoryStore::TYPES.include?(type_sym)
        return err("slug must be 1-64 chars")       unless slug.is_a?(String) && (1..64).cover?(slug.length)
        return err("description required")          if description.to_s.strip.empty?
        return err("body required")                 if body.to_s.strip.empty?

        store   = V1::MemoryStore.new
        existed = !store.find(type_sym, slug).nil?
        store.upsert(type_sym, slug, description: description, body: body)

        {ok: true, type: type, slug: slug, created: !existed}
      rescue => e
        Rails.logger.error("[V1::Tools::SaveMemory] #{e.class}: #{e.message}")
        err("internal_error: #{e.message}")
      end

      private

      def err(message) = {ok: false, error: message}
    end
  end
end
```

- [ ] **Step 5: Run tests**

Run: `bin/rails test test/tools/v1/save_memory_test.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/tools/v1/save_memory.rb test/tools/v1/save_memory_test.rb
git commit -m "feat(v1): SaveMemory tool"
```

---

## Task 14: `V1::Tools::DeleteMemory`

**Files:**
- Create: `app/tools/v1/delete_memory.rb`
- Create: `test/tools/v1/delete_memory_test.rb`

- [ ] **Step 1: Write failing tests**

`test/tools/v1/delete_memory_test.rb`:

```ruby
require "test_helper"

class V1::Tools::DeleteMemoryTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "removes an existing entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "d", body: "b")
      result = V1::Tools::DeleteMemory.new.execute(type: "user", slug: "role")
      assert_equal({ok: true, type: "user", slug: "role"}, result)
      assert_nil V1::MemoryStore.new.find(:user, "role")
    end
  end

  test "returns not_found for missing slug" do
    with_tmp_memory_root do
      result = V1::Tools::DeleteMemory.new.execute(type: "user", slug: "ghost")
      refute result[:ok]
      assert_equal "not_found", result[:error]
    end
  end

  test "rejects unknown type" do
    with_tmp_memory_root do
      result = V1::Tools::DeleteMemory.new.execute(type: "nope", slug: "x")
      refute result[:ok]
      assert_match(/unknown type/i, result[:error])
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/tools/v1/delete_memory_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement**

`app/tools/v1/delete_memory.rb`:

```ruby
module V1
  module Tools
    class DeleteMemory < RubyLLM::Tool
      description <<~DESC
        Delete a previously saved memory. Use when the user says to forget
        something or when a memory is no longer accurate and should be
        removed rather than updated.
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
        Rails.logger.error("[V1::Tools::DeleteMemory] #{e.class}: #{e.message}")
        {ok: false, error: "internal_error: #{e.message}"}
      end
    end
  end
end
```

- [ ] **Step 4: Run tests**

Run: `bin/rails test test/tools/v1/delete_memory_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/tools/v1/delete_memory.rb test/tools/v1/delete_memory_test.rb
git commit -m "feat(v1): DeleteMemory tool"
```

---

## Task 15: Test support — `RubyLLMStub`

**Files:**
- Create: `test/support/ruby_llm_stub.rb`
- Create: `test/support/ruby_llm_stub_test.rb`

The stub intercepts `V1::ChatAgent#ask` so controller + system tests never hit Gemini. It accepts a scripted sequence of tool calls + a final reply.

- [ ] **Step 1: Implement**

`test/support/ruby_llm_stub.rb`:

```ruby
module RubyLLMStub
  # Usage:
  #   RubyLLMStub.script(V1::ChatAgent) do |turn|
  #     turn.tool_call V1::Tools::SaveMemory, type: "user", slug: "role",
  #                    description: "Senior Ruby engineer", body: "Works at CM42."
  #     turn.reply "Saved that to your user memories."
  #   end
  def self.script(agent_class, &block)
    script = Turn.new
    block.call(script)
    agent_class.define_method(:ask) do |content|
      script.tool_calls.each { |tc| tc[:tool_class].new.execute(**tc[:args]) }
      OpenStruct.new(
        content: script.final_reply,
        tool_calls: script.tool_calls.map { |tc| {name: tc[:tool_class].name, arguments: tc[:args]} }
      )
    end
  end

  def self.reset!(agent_class)
    agent_class.send(:remove_method, :ask) if agent_class.instance_methods(false).include?(:ask)
  end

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
end
```

- [ ] **Step 2: Self-test the stub**

`test/support/ruby_llm_stub_test.rb`:

```ruby
require "test_helper"

class RubyLLMStubTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  class FakeAgent
    def ask(_) = raise "stub did not replace ask"
  end

  test "script replaces #ask and runs tool calls" do
    with_tmp_memory_root do
      RubyLLMStub.script(FakeAgent) do |t|
        t.tool_call V1::Tools::SaveMemory, type: "user", slug: "role",
                    description: "Senior Ruby engineer", body: "Works at CM42."
        t.reply "Saved."
      end

      reply = FakeAgent.new.ask("Hi, I'm a senior Ruby engineer")
      assert_equal "Saved.", reply.content
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
    ensure
      RubyLLMStub.reset!(FakeAgent)
    end
  end
end
```

- [ ] **Step 3: Run**

Run: `bin/rails test test/support/ruby_llm_stub_test.rb`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add test/support/ruby_llm_stub.rb test/support/ruby_llm_stub_test.rb
git commit -m "test(v1): add RubyLLMStub for controller and system tests"
```

---

## Task 16: `V1::ChatAgent`

**Files:**
- Create: `app/agents/v1/chat_agent.rb`
- Create: `app/agents/v1/chat_agent.prompt.md`
- Modify: `config/application.rb` (autoload `app/agents` and `app/tools`)
- Create: `test/agents/v1/chat_agent_test.rb`

- [ ] **Step 1: Confirm autoload paths**

In `config/application.rb`, inside `class Application`:

```ruby
config.autoload_lib(ignore: %w[assets tasks])
config.autoload_paths += %W[#{root}/app/agents #{root}/app/tools #{root}/app/services]
```

(`app/services` is autoloaded by Rails convention; including it here is a no-op but makes autoload explicit alongside the new dirs.)

- [ ] **Step 2: Write the prompt template**

`app/agents/v1/chat_agent.prompt.md`:

```markdown
You are Memory Bank, a personal chat assistant with a persistent, file-based memory system.

Today's date: %{current_date}

You have two tools: `save_memory` and `delete_memory`. Call them whenever the user
reveals a durable fact about themselves, a preference about how you collaborate, an
ongoing project, or a reference to an external resource. When the user asks you to
forget something, call `delete_memory`.

Use these types:
- `user` — who the user is (role, skills, responsibilities, knowledge)
- `feedback` — how the user wants to collaborate (corrections, style preferences)
- `project` — ongoing work, deadlines, stakeholders, motivations
- `reference` — pointers to external systems, dashboards, docs

Current memories:

%{memories}
```

- [ ] **Step 3: Write failing tests**

`test/agents/v1/chat_agent_test.rb`:

```ruby
require "test_helper"

class V1::ChatAgentTest < ActiveSupport::TestCase
  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V1::ChatAgent.model_id
  end

  test "persists chats through the Chat model" do
    assert_equal Chat, V1::ChatAgent.chat_model
  end

  test "exposes both memory tools" do
    tool_classes = V1::ChatAgent.new.tools.map(&:class)
    assert_includes tool_classes, V1::Tools::SaveMemory
    assert_includes tool_classes, V1::Tools::DeleteMemory
  end
end
```

- [ ] **Step 4: Confirm failure**

Run: `bin/rails test test/agents/v1/chat_agent_test.rb`
Expected: FAIL.

- [ ] **Step 5: Implement**

`app/agents/v1/chat_agent.rb`:

```ruby
module V1
  class ChatAgent < RubyLLM::Agent
    chat_model Chat
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v1/chat_agent.prompt.md")).freeze

    instructions PROMPT_TEMPLATE,
                 current_date: -> { Date.current.iso8601 },
                 memories:     -> { V1::MemoryStore.new.render_for_prompt }

    tools do
      [V1::Tools::SaveMemory.new, V1::Tools::DeleteMemory.new]
    end
  end
end
```

**If the RubyLLM `instructions` DSL differs from the above** (the exact signature varies between minor versions), keep the template + interpolation-keys shape and adapt the call syntax so the final rendered system prompt is the template with `current_date` and `memories` substituted.

- [ ] **Step 6: Run tests**

Run: `bin/rails test test/agents/v1/chat_agent_test.rb`
Expected: PASS.

If `V1::ChatAgent.model_id` or `.chat_model` don't exist as public readers, query the equivalent RubyLLM accessor (e.g. `V1::ChatAgent.new.model.id`) and adjust the assertions.

- [ ] **Step 7: Commit**

```bash
git add app/agents/ config/application.rb test/agents/
git commit -m "feat(v1): ChatAgent with memory tools and Gemini config"
```

---

## Task 17: Routes, root redirect, and V1 layout shell

**Files:**
- Modify: `config/routes.rb`
- Create: `app/views/layouts/v1.html.erb`
- Create: `app/assets/stylesheets/v1.css`
- Create: `test/integration/routes_test.rb`

- [ ] **Step 1: Write failing route tests**

`test/integration/routes_test.rb`:

```ruby
require "test_helper"

class RoutesTest < ActionDispatch::IntegrationTest
  test "root redirects to /v1/chats" do
    get "/"
    assert_redirected_to "/v1/chats"
  end

  test "v1 chats index routes" do
    assert_routing "/v1/chats", controller: "v1/chats", action: "index"
  end

  test "v1 memory update route requires known type" do
    assert_routing(
      { method: "patch", path: "/v1/memories/user/role" },
      controller: "v1/memories", action: "update", type: "user", slug: "role"
    )
    assert_raises(ActionController::RoutingError) do
      Rails.application.routes.recognize_path("/v1/memories/bogus/x", method: :patch)
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/integration/routes_test.rb`
Expected: FAIL.

- [ ] **Step 3: Write routes**

Replace `config/routes.rb` contents:

```ruby
Rails.application.routes.draw do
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
end
```

- [ ] **Step 4: Create layout**

`app/views/layouts/v1.html.erb`:

```erb
<!DOCTYPE html>
<html>
  <head>
    <title>Memory Bank · V1</title>
    <%= csrf_meta_tags %>
    <%= csp_meta_tag %>
    <%= stylesheet_link_tag "v1", "data-turbo-track": "reload" %>
    <%= javascript_importmap_tags %>
  </head>
  <body>
    <main class="v1-app">
      <%= yield %>
    </main>
  </body>
</html>
```

- [ ] **Step 5: Create stylesheet stub**

`app/assets/stylesheets/v1.css`:

```css
.v1-app { display: grid; grid-template-columns: 240px 1fr 320px; min-height: 100vh; }
.v1-app .chats-list { border-right: 1px solid #e5e7eb; padding: 1rem; }
.v1-app .chat-thread { padding: 1rem; display: flex; flex-direction: column; gap: 0.75rem; }
.v1-app .memories-panel { border-left: 1px solid #e5e7eb; padding: 1rem; overflow-y: auto; }
.v1-app .composer textarea { width: 100%; min-height: 3rem; resize: vertical; }
.v1-app .message.user { background: #eef2ff; padding: 0.5rem 0.75rem; border-radius: 8px; align-self: flex-end; max-width: 70ch; }
.v1-app .message.assistant { background: #f8fafc; padding: 0.5rem 0.75rem; border-radius: 8px; align-self: flex-start; max-width: 70ch; }
.v1-app .tool-call-chip { font-size: 0.75rem; color: #0f766e; background: #ccfbf1; padding: 0.15rem 0.5rem; border-radius: 999px; display: inline-block; margin-top: 0.25rem; }
.v1-app .memory-entry { border: 1px solid #e5e7eb; padding: 0.5rem; border-radius: 6px; margin-bottom: 0.5rem; cursor: pointer; }
.v1-app .memory-entry:hover { background: #f9fafb; }
.v1-app .drawer { position: fixed; top: 0; right: 0; width: 400px; height: 100vh; background: white; border-left: 1px solid #e5e7eb; padding: 1rem; box-shadow: -4px 0 16px rgba(0,0,0,0.05); }
.v1-app .drawer[hidden] { display: none; }
```

- [ ] **Step 6: Run route tests**

Run: `bin/rails test test/integration/routes_test.rb`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add config/routes.rb app/views/layouts/v1.html.erb app/assets/stylesheets/v1.css test/integration/routes_test.rb
git commit -m "feat(v1): routes, root redirect, v1 layout and stylesheet"
```

---

## Task 18: `V1::ChatsController` and views

**Files:**
- Create: `app/controllers/v1/application_controller.rb`
- Create: `app/controllers/v1/chats_controller.rb`
- Create: `app/views/v1/chats/index.html.erb`
- Create: `app/views/v1/chats/show.html.erb`
- Create: `app/views/v1/chats/_sidebar.html.erb`
- Create: `app/views/v1/chats/_message.html.erb`
- Create: `app/views/v1/chats/_tool_call_chip.html.erb`
- Create: `app/views/v1/chats/_composer.html.erb`
- Create: `test/controllers/v1/chats_controller_test.rb`

- [ ] **Step 1: Write failing controller tests**

`test/controllers/v1/chats_controller_test.rb`:

```ruby
require "test_helper"

class V1::ChatsControllerTest < ActionDispatch::IntegrationTest
  test "index lists only v1 chats" do
    v1 = Chat.create!(version: "v1", title: "Hello")
    Chat.create!(version: "v2", title: "Should not appear")
    get "/v1/chats"
    assert_response :success
    assert_select "a", text: /Hello/
    assert_select "a", text: /Should not appear/, count: 0
    assert_equal [v1.id], assigns(:chats).map(&:id)
  end

  test "create builds a v1 chat and redirects to show" do
    assert_difference -> { Chat.where(version: "v1").count } do
      post "/v1/chats"
    end
    assert_redirected_to "/v1/chats/#{Chat.last.id}"
    assert_equal "v1", Chat.last.version
  end

  test "show renders the chat" do
    chat = Chat.create!(version: "v1", title: "Hi")
    get "/v1/chats/#{chat.id}"
    assert_response :success
  end

  test "destroy removes the chat" do
    chat = Chat.create!(version: "v1", title: "Hi")
    assert_difference -> { Chat.count }, -1 do
      delete "/v1/chats/#{chat.id}"
    end
    assert_redirected_to "/v1/chats"
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/controllers/v1/chats_controller_test.rb`
Expected: FAIL (no controllers yet).

- [ ] **Step 3: Base controller**

`app/controllers/v1/application_controller.rb`:

```ruby
module V1
  class ApplicationController < ::ApplicationController
    layout "v1"
  end
end
```

- [ ] **Step 4: Chats controller**

`app/controllers/v1/chats_controller.rb`:

```ruby
module V1
  class ChatsController < ApplicationController
    before_action :set_chat, only: %i[show destroy]

    def index
      @chats = Chat.where(version: "v1").order(updated_at: :desc)
    end

    def show
      @chats    = Chat.where(version: "v1").order(updated_at: :desc)
      @messages = @chat.messages.order(:created_at)
      @memories = V1::MemoryStore.new.load_all
    end

    def create
      chat = V1::ChatAgent.create!(version: "v1")
      redirect_to v1_chat_path(chat)
    end

    def destroy
      @chat.destroy
      redirect_to v1_chats_path
    end

    private

    def set_chat
      @chat = Chat.where(version: "v1").find(params[:id])
    end
  end
end
```

**Note:** If `V1::ChatAgent.create!` doesn't accept the `version:` kwarg directly (depends on how the RubyLLM `chat_model` integration forwards attrs), fall back to:

```ruby
chat = Chat.create!(version: "v1", model_id: V1::ChatAgent.model)
V1::ChatAgent.find(chat.id).sync_instructions!
redirect_to v1_chat_path(chat)
```

- [ ] **Step 5: Views**

`app/views/v1/chats/index.html.erb`:

```erb
<section class="chats-list">
  <%= render "sidebar", chats: @chats, current_chat: nil %>
  <%= button_to "New chat", v1_chats_path, method: :post %>
</section>
<section class="chat-thread empty-state">
  <p>Pick a chat or start a new one.</p>
</section>
<aside class="memories-panel" id="memories-panel">
  <em>No chat selected.</em>
</aside>
```

`app/views/v1/chats/_sidebar.html.erb`:

```erb
<nav aria-label="Chats">
  <% chats.each do |chat| %>
    <%= link_to (chat.title.presence || "Untitled"), v1_chat_path(chat),
        class: ("active" if current_chat&.id == chat.id) %>
  <% end %>
</nav>
```

`app/views/v1/chats/show.html.erb`:

```erb
<section class="chats-list">
  <%= render "sidebar", chats: @chats, current_chat: @chat %>
  <%= button_to "New chat", v1_chats_path, method: :post %>
</section>

<section class="chat-thread" id="chat-thread">
  <%= turbo_stream_from dom_id(@chat) %>
  <div id="messages">
    <%= render partial: "message", collection: @messages, as: :message %>
  </div>
  <%= render "composer", chat: @chat %>
</section>

<aside class="memories-panel" id="memories-panel">
  <%= render "v1/memories/panel", memories: @memories %>
</aside>
```

`app/views/v1/chats/_message.html.erb`:

```erb
<div class="message <%= message.role %>" id="<%= dom_id(message) %>">
  <p><%= simple_format(message.content) %></p>
  <% message.tool_calls.each do |tc| %>
    <%= render "tool_call_chip", tool_call: tc %>
  <% end %>
</div>
```

`app/views/v1/chats/_tool_call_chip.html.erb`:

```erb
<span class="tool-call-chip">
  <%= tool_call.name %>
  <% if tool_call.arguments["type"] && tool_call.arguments["slug"] %>
    → <%= tool_call.arguments["type"] %>/<%= tool_call.arguments["slug"] %>
  <% end %>
</span>
```

`app/views/v1/chats/_composer.html.erb`:

```erb
<%= form_with url: v1_chat_messages_path(chat), method: :post,
              data: { controller: "chat-form" }, class: "composer" do |f| %>
  <%= f.text_area :content, placeholder: "Message", rows: 2,
                  data: { "chat-form-target": "textarea" } %>
  <%= f.submit "Send" %>
<% end %>
```

- [ ] **Step 6: Run controller tests**

Run: `bin/rails test test/controllers/v1/chats_controller_test.rb`
Expected: PASS.

- [ ] **Step 7: Smoke-check in a browser (optional)**

Run: `bin/rails server` and visit `/v1/chats`. Confirm the empty-state page renders.

- [ ] **Step 8: Commit**

```bash
git add app/controllers/v1/application_controller.rb app/controllers/v1/chats_controller.rb app/views/v1/chats test/controllers/v1/chats_controller_test.rb
git commit -m "feat(v1): chats controller, sidebar, and chat thread views"
```

---

## Task 19: `V1::MessagesController` with agent integration

**Files:**
- Create: `app/controllers/v1/messages_controller.rb`
- Create: `app/views/v1/messages/create.turbo_stream.erb`
- Create: `test/controllers/v1/messages_controller_test.rb`

- [ ] **Step 1: Write failing tests**

`test/controllers/v1/messages_controller_test.rb`:

```ruby
require "test_helper"

class V1::MessagesControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper

  setup do
    @chat = Chat.create!(version: "v1")
  end

  teardown { RubyLLMStub.reset!(V1::ChatAgent) }

  test "create persists user message, invokes agent, triggers memory save" do
    with_tmp_memory_root do
      RubyLLMStub.script(V1::ChatAgent) do |t|
        t.tool_call V1::Tools::SaveMemory,
                    type: "user", slug: "role",
                    description: "Senior Ruby engineer", body: "Works at CM42."
        t.reply "Got it — saved that to your user memories."
      end

      post "/v1/chats/#{@chat.id}/messages",
           params: { content: "Hi, I'm a senior Ruby engineer at CM42." },
           as: :turbo_stream

      assert_response :success
      assert_match 'turbo-stream action="append"', response.body
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
    end
  end

  test "create sets chat title from first user message when title blank" do
    with_tmp_memory_root do
      RubyLLMStub.script(V1::ChatAgent) { |t| t.reply "ok" }

      post "/v1/chats/#{@chat.id}/messages",
           params: { content: "Hi there friends" },
           as: :turbo_stream

      assert_match(/Hi there friends/, @chat.reload.title.to_s)
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/controllers/v1/messages_controller_test.rb`
Expected: FAIL.

- [ ] **Step 3: Implement**

`app/controllers/v1/messages_controller.rb`:

```ruby
module V1
  class MessagesController < ApplicationController
    def create
      @chat = Chat.where(version: "v1").find(params[:chat_id])
      content = params.require(:content)

      assign_title_if_blank(content)

      @user_message = @chat.messages.create!(role: "user", content: content)
      agent = V1::ChatAgent.find(@chat.id)
      response = agent.ask(content)
      @assistant_message = @chat.messages.order(:created_at).last

      @memories = V1::MemoryStore.new.load_all

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v1_chat_path(@chat) }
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
  end
end
```

- [ ] **Step 4: Turbo response template**

`app/views/v1/messages/create.turbo_stream.erb`:

```erb
<%= turbo_stream.append "messages" do %>
  <%= render "v1/chats/message", message: @user_message %>
<% end %>
<%= turbo_stream.append "messages" do %>
  <%= render "v1/chats/message", message: @assistant_message %>
<% end %>
<%= turbo_stream.replace "memories-panel" do %>
  <%= render "v1/memories/panel", memories: @memories %>
<% end %>
```

Also create an error template `app/views/v1/messages/error.turbo_stream.erb`:

```erb
<%= turbo_stream.append "messages" do %>
  <div class="message assistant error">
    <p>Gemini request failed: <%= @error %>.</p>
  </div>
<% end %>
```

- [ ] **Step 5: Run tests**

Run: `bin/rails test test/controllers/v1/messages_controller_test.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/controllers/v1/messages_controller.rb app/views/v1/messages/ test/controllers/v1/messages_controller_test.rb
git commit -m "feat(v1): messages controller with agent integration and Turbo response"
```

---

## Task 20: `V1::MemoriesController` and memory UI

**Files:**
- Create: `app/controllers/v1/memories_controller.rb`
- Create: `app/views/v1/memories/index.html.erb`
- Create: `app/views/v1/memories/_panel.html.erb`
- Create: `app/views/v1/memories/_entry.html.erb`
- Create: `app/views/v1/memories/_drawer.html.erb`
- Create: `app/views/v1/memories/create.turbo_stream.erb`
- Create: `app/views/v1/memories/update.turbo_stream.erb`
- Create: `app/views/v1/memories/destroy.turbo_stream.erb`
- Create: `test/controllers/v1/memories_controller_test.rb`

- [ ] **Step 1: Write failing tests**

`test/controllers/v1/memories_controller_test.rb`:

```ruby
require "test_helper"

class V1::MemoriesControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper

  test "index renders all memories" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "r", body: "b")
      get "/v1/memories"
      assert_response :success
      assert_match "role", response.body
    end
  end

  test "create upserts a new entry" do
    with_tmp_memory_root do
      post "/v1/memories",
           params: { type: "user", slug: "role", description: "d", body: "b" },
           as: :turbo_stream
      assert_response :success
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
    end
  end

  test "update modifies an entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "old", body: "old")
      patch "/v1/memories/user/role",
            params: { description: "new", body: "new body" },
            as: :turbo_stream
      assert_response :success
      assert_equal "new body", V1::MemoryStore.new.find(:user, "role").body.strip
    end
  end

  test "destroy removes an entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "d", body: "b")
      delete "/v1/memories/user/role", as: :turbo_stream
      assert_response :success
      assert_nil V1::MemoryStore.new.find(:user, "role")
    end
  end

  test "destroy returns 404 for unknown slug" do
    with_tmp_memory_root do
      delete "/v1/memories/user/ghost", as: :turbo_stream
      assert_response :not_found
    end
  end
end
```

- [ ] **Step 2: Confirm failure**

Run: `bin/rails test test/controllers/v1/memories_controller_test.rb`
Expected: FAIL.

- [ ] **Step 3: Controller**

`app/controllers/v1/memories_controller.rb`:

```ruby
module V1
  class MemoriesController < ApplicationController
    before_action :resolve_type, only: %i[update destroy create]

    def index
      @memories = V1::MemoryStore.new.load_all
    end

    def create
      result = V1::Tools::SaveMemory.new.execute(
        type: params.require(:type),
        slug: params.require(:slug),
        description: params.require(:description),
        body: params.require(:body)
      )
      if result[:ok]
        @memories = V1::MemoryStore.new.load_all
        respond_to do |format|
          format.turbo_stream
          format.html { redirect_to v1_memories_path }
        end
      else
        render plain: result[:error], status: :unprocessable_entity
      end
    end

    def update
      store = V1::MemoryStore.new
      existing = store.find(@type, params[:slug])
      return head :not_found unless existing

      store.upsert(@type, params[:slug],
                   description: params.require(:description),
                   body: params.require(:body))
      @memories = store.load_all
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v1_memories_path }
      end
    end

    def destroy
      store = V1::MemoryStore.new
      return head :not_found unless store.delete(@type, params[:slug])
      @memories = store.load_all
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v1_memories_path }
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

- [ ] **Step 4: Views**

`app/views/v1/memories/index.html.erb`:

```erb
<section class="chats-list"><em>Memories</em></section>
<section class="chat-thread">
  <%= render "panel", memories: @memories %>
</section>
<aside class="memories-panel"></aside>
```

`app/views/v1/memories/_panel.html.erb`:

```erb
<section id="memories-panel" data-controller="memory-drawer">
  <% V1::MemoryStore::TYPES.each do |type| %>
    <details open>
      <summary><strong><%= type.to_s.capitalize %></strong></summary>
      <% Array(memories[type]).each do |entry| %>
        <%= render "entry", type: type, entry: entry %>
      <% end %>
      <%= render "drawer", type: type, entry: nil %>
      <button type="button" data-action="memory-drawer#openNew" data-type="<%= type %>">+ New</button>
    </details>
  <% end %>
</section>
```

`app/views/v1/memories/_entry.html.erb`:

```erb
<article class="memory-entry" data-action="click->memory-drawer#open"
         data-type="<%= type %>" data-slug="<%= entry.slug %>"
         data-description="<%= entry.description %>" data-body="<%= entry.body %>">
  <strong><%= entry.slug %></strong>
  <p><%= entry.description %></p>
</article>
```

`app/views/v1/memories/_drawer.html.erb`:

```erb
<aside class="drawer" hidden data-memory-drawer-target="drawer">
  <%= form_with url: v1_memories_path, method: :post, data: { memory_drawer_target: "form" } do |f| %>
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

`app/views/v1/memories/create.turbo_stream.erb`, `update.turbo_stream.erb`, `destroy.turbo_stream.erb` (all identical bodies):

```erb
<%= turbo_stream.replace "memories-panel" do %>
  <%= render "panel", memories: @memories %>
<% end %>
```

- [ ] **Step 5: Run tests**

Run: `bin/rails test test/controllers/v1/memories_controller_test.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/controllers/v1/memories_controller.rb app/views/v1/memories test/controllers/v1/memories_controller_test.rb
git commit -m "feat(v1): memories controller and UI"
```

---

## Task 21: Stimulus controllers

**Files:**
- Create: `app/javascript/controllers/chat_form_controller.js`
- Create: `app/javascript/controllers/memory_drawer_controller.js`
- Modify: `app/javascript/controllers/index.js` (register them; file exists from Rails default)

- [ ] **Step 1: Implement chat form controller**

`app/javascript/controllers/chat_form_controller.js`:

```javascript
import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["textarea"]

  connect() {
    this.textareaTarget.addEventListener("keydown", this.onKeydown)
    this.textareaTarget.addEventListener("input", this.autosize)
  }

  disconnect() {
    this.textareaTarget.removeEventListener("keydown", this.onKeydown)
    this.textareaTarget.removeEventListener("input", this.autosize)
  }

  onKeydown = (event) => {
    if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault()
      this.element.requestSubmit()
    }
  }

  autosize = () => {
    const el = this.textareaTarget
    el.style.height = "auto"
    el.style.height = el.scrollHeight + "px"
  }
}
```

- [ ] **Step 2: Implement memory drawer controller**

`app/javascript/controllers/memory_drawer_controller.js`:

```javascript
import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["drawer", "form", "typeField", "slugField", "descField", "bodyField"]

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
    const url = `/v1/memories/${this.typeFieldTarget.value}/${this.slugFieldTarget.value}`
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
      this.formTarget.action = `/v1/memories/${type}/${slug}`
      this.formTarget.querySelector('input[name=_method]')?.remove()
      const methodInput = document.createElement("input")
      methodInput.type = "hidden"; methodInput.name = "_method"; methodInput.value = "patch"
      this.formTarget.prepend(methodInput)
    } else {
      this.formTarget.action = "/v1/memories"
      this.formTarget.querySelector('input[name=_method]')?.remove()
    }
    this.drawerTarget.hidden = false
  }
}
```

- [ ] **Step 3: Register both**

The Rails default `app/javascript/controllers/index.js` uses `eagerLoadControllersFrom("controllers", application)` which auto-registers by filename; nothing to change. Verify by inspecting the file — if it uses explicit imports, add entries for both controllers.

- [ ] **Step 4: Smoke-check in a browser**

Run: `bin/rails server`, open `/v1/memories`, click "+ New" for the User type, confirm the drawer appears. Fill in slug/description/body, save, confirm the entry appears in the panel.

- [ ] **Step 5: Commit**

```bash
git add app/javascript/controllers/
git commit -m "feat(v1): Stimulus controllers for chat form and memory drawer"
```

---

## Task 22: Golden-path system test

**Files:**
- Create: `test/system/v1/chat_flow_test.rb`

- [ ] **Step 1: Write the test**

`test/system/v1/chat_flow_test.rb`:

```ruby
require "application_system_test_case"

class V1::ChatFlowTest < ApplicationSystemTestCase
  include MemoryStoreHelper

  teardown { RubyLLMStub.reset!(V1::ChatAgent) }

  test "sending a message that triggers save_memory updates the UI end to end" do
    with_tmp_memory_root do
      RubyLLMStub.script(V1::ChatAgent) do |t|
        t.tool_call V1::Tools::SaveMemory,
                    type: "user", slug: "role",
                    description: "Senior Ruby engineer", body: "Works at CM42."
        t.reply "Got it — saved that to your user memories."
      end

      visit "/v1/chats"
      click_button "New chat"

      fill_in "content", with: "Hi, I'm a senior Ruby engineer at CM42."
      click_button "Send"

      assert_selector ".message.user",      text: "Hi, I'm a senior Ruby engineer at CM42."
      assert_selector ".message.assistant", text: "Got it — saved that to your user memories."
      assert_selector ".memory-entry",      text: "role"
    end
  end
end
```

- [ ] **Step 2: Run**

Run: `bin/rails test:system`
Expected: PASS.

If Capybara/Selenium complains about a missing browser in the CI sandbox, switch to `driven_by :rack_test` in `application_system_test_case.rb` for V1 (no JS interactions are asserted) and note the limitation — Turbo Stream responses still render.

- [ ] **Step 3: Commit**

```bash
git add test/system/v1/chat_flow_test.rb
git commit -m "test(v1): golden-path system test for chat + memory save"
```

---

## Task 23: README update

**Files:**
- Modify: `README.md`

- [ ] **Step 1: Rewrite README**

Replace the generated README boilerplate with:

```markdown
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
- `app/tools/v1/*.rb` — LLM-callable tools.
- `app/services/v1/memory_store.rb` — file CRUD.
- `storage/memory/*.md` — memories (gitignored).
- `docs/superpowers/specs/2026-04-22-memory-bank-v1-design.md` — design spec.
```

- [ ] **Step 2: Commit**

```bash
git add README.md
git commit -m "docs: rewrite README for v1"
```

---

## Task 24: Full test run + manual smoke

- [ ] **Step 1: Run the complete suite**

Run: `bin/rails test && bin/rails test:system`
Expected: all green.

- [ ] **Step 2: Manual smoke**

1. `bin/rails server` (with a real Gemini key configured).
2. Visit http://localhost:3000 — redirects to `/v1/chats`.
3. Start a new chat; type a sentence that reveals a durable fact ("I'm a senior Rails engineer at Codeminer42.").
4. Confirm the assistant replies, a tool-call chip appears under the assistant message, and the new entry shows up in the User section of the memories panel.
5. Open the entry in the drawer, edit the body, save; confirm the panel updates.
6. Tell the assistant to "forget that"; confirm the entry disappears from the panel.
7. Refresh the page; confirm the chat and all memories persist.

- [ ] **Step 3: Tag V1**

```bash
git tag v1.0.0 -m "Memory Bank V1"
```

---

## Self-review

**Spec coverage:**

| Spec section | Covered by task |
|---|---|
| §3 Architecture (controllers / agent+tools / storage) | Tasks 13–14, 16, 18–20 |
| §4 Taxonomy (four fixed types) | Task 7 (`TYPES` constant), Task 13/14 (validation) |
| §5.1–5.2 Tables and V1 migration | Tasks 2, 4 |
| §5.3 Memory file layout & format | Tasks 7–12 |
| §6.1 `V1::ChatAgent` | Task 16 |
| §6.2 Tools | Tasks 13, 14 |
| §6.3 `V1::MemoryStore` API | Tasks 6–12 |
| §6.4 Controllers | Tasks 18, 19, 20 |
| §6.5 Routes | Task 17 |
| §6.6 Views | Tasks 17, 18, 20 |
| §6.7 Stimulus | Task 21 |
| §6.8 Styling | Task 17 |
| §7 Chat flow | Task 19 |
| §8.1 LLM failures | Task 19 (error template + `rescue RubyLLM::Error`) |
| §8.2 Tool failures | Tasks 13, 14 (structured error returns) |
| §8.3 Parse/write resilience | Tasks 8, 9, 12 |
| §8.4 Missing credentials | Task 3 |
| §9 Testing | Tasks 6–16, 18–20, 22 |
| §10 Configuration | Tasks 3, 5 |

No gaps.

**Placeholder scan:** No TODO/TBD tokens. Two places flag implementation-level adaptation (RubyLLM `instructions` DSL in Task 16 and `V1::ChatAgent.create!` attrs in Task 18) — both give a named fallback so the engineer isn't stranded.

**Type consistency:** `V1::MemoryStore::TYPES` is used consistently as `%i[user feedback project reference]` across Tasks 7, 13, 14, 17, 20. `MemoryEntry` interface (`slug`, `description`, `body`, `saved_at`, `updated_at`) is used consistently across Tasks 6–12 and the rendered prompt. Tool return shapes (`{ok: true, …}` / `{ok: false, error: …}`) are consistent across Tasks 13, 14, 19, 20.
