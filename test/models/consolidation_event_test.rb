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
