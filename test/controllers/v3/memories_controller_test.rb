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
