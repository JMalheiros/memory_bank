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
