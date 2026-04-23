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
    chat    = Chat.create!(version: "v4")
    message = chat.messages.create!(role: "user", content: "hi")
    @store.upsert(:user, "role", description: "Senior dev", body: "body",
                  provenance: {chat_id: chat.id, message_id: message.id})
    result = @tool.execute(type: "user", slug: "role")

    refute result.key?(:description), "result should not include description: #{result.inspect}"
    refute result.key?(:created_by_chat_id)
    refute result.key?(:last_updated_by_chat_id)
    refute result.key?(:updated_at)
    refute result.key?(:created_at)
  end
end
