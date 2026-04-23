require "test_helper"

class V4::ChatsControllerTest < ActionDispatch::IntegrationTest
  test "index scopes to version: v4 only" do
    Chat.create!(version: "v3", title: "v3 chat")
    v4_chat = Chat.create!(version: "v4", title: "v4 chat")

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
    chat = Chat.create!(version: "v4")
    chat.messages.create!(role: "user", content: "hello")
    ConsolidationEvent.create!(
      chat: chat, user_message_count: 15,
      saves_count: 1, updates_count: 0, deletes_count: 0, summary_operations: []
    )

    get v4_chat_path(chat)
    assert_response :success
    assert_includes @response.body, "hello"
  end

  test "destroy removes chat and cascades consolidation events" do
    chat = Chat.create!(version: "v4")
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
