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
