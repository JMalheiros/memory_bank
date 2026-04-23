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

    # Build a colliding AR object whose save! raises RecordNotUnique once (DB-level
    # collision), bypassing model validations to keep the rescue clause narrow.
    colliding = Memory.new(type_tag: "user", slug: "role", description: "d", body: "second")
    raised    = false
    colliding.define_singleton_method(:save!) do |*args, **kw|
      unless raised
        raised = true
        raise ActiveRecord::RecordNotUnique, "simulated DB unique collision"
      end
      super(*args, **kw)
    end

    @store.stub :fetch_or_build, colliding do
      result = @store.upsert(:user, "role", description: "d", body: "third", provenance: nil)
      assert result[:memory].persisted?
      assert_equal "third", result[:memory].body
      refute result[:created]
    end
  end
end
