require "test_helper"

class V1::MemoryStoreTest < ActiveSupport::TestCase
  include MemoryStoreHelper
  include ActiveSupport::Testing::TimeHelpers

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

  test "upsert appends a new entry when slug is new" do
    with_tmp_memory_root do |root|
      store = V1::MemoryStore.new
      freeze_time = Time.utc(2026, 4, 22, 14, 53)
      travel_to(freeze_time) do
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
      travel_to(Time.utc(2026, 4, 22, 14, 53)) do
        store.upsert(:user, "role", description: "Senior", body: "Old.")
      end
      travel_to(Time.utc(2026, 4, 22, 15, 10)) do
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

      io = StringIO.new
      prior = Rails.logger
      Rails.logger = Logger.new(io)
      begin
        entries = V1::MemoryStore.new.list(:user)
        assert_equal 1, entries.size
        assert_equal "First", entries.first.description
      ensure
        Rails.logger = prior
      end
      assert_match(/duplicate slug/, io.string)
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
end
