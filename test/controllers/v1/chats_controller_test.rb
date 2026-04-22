require "test_helper"

class V1::ChatsControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper

  test "index lists only v1 chats" do
    with_tmp_memory_root do
      v1 = Chat.create!(version: "v1", title: "Hello")
      Chat.create!(version: "v2", title: "Should not appear")
      get "/v1/chats"
      assert_response :success
      assert_select "a", text: /Hello/
      assert_select "a", text: /Should not appear/, count: 0
    end
  end

  test "create builds a v1 chat and redirects to show" do
    with_tmp_memory_root do
      assert_difference -> { Chat.where(version: "v1").count } do
        post "/v1/chats"
      end
      assert_redirected_to "/v1/chats/#{Chat.last.id}"
      assert_equal "v1", Chat.last.version
    end
  end

  test "show renders the chat" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v1", title: "Hi")
      get "/v1/chats/#{chat.id}"
      assert_response :success
    end
  end

  test "destroy removes the chat" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v1", title: "Hi")
      assert_difference -> { Chat.count }, -1 do
        delete "/v1/chats/#{chat.id}"
      end
      assert_redirected_to "/v1/chats"
    end
  end
end
