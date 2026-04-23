require "test_helper"

class RubyLLMStubV3Test < ActiveSupport::TestCase
  teardown do
    RubyLLMStub.reset!(V3::ChatAgent)
    RubyLLMStub.reset_consolidation!(V3::ConsolidationAgent)
  end

  test "script injects provenance lambda into V3 SaveMemory so inserts stamp FKs" do
    chat = Chat.create!(version: "v3")

    RubyLLMStub.script(V3::ChatAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "user", slug: "role", description: "d", body: "Works at CM42."
      t.reply "Saved."
    end

    V3::ChatAgent.find(chat.id).ask("Hi, I'm a senior engineer.")

    memory = Memory.find_by!(type_tag: "user", slug: "role")
    assert_equal chat.id, memory.created_by_chat_id
    assert_equal chat.messages.where(role: "user").last.id, memory.created_by_message_id
  end

  test "script_consolidation injects provenance bound to the boundary message" do
    chat = Chat.create!(version: "v3")
    1.upto(15) { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    boundary_msg = chat.messages.where(role: "user").order(:id).last

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "project", slug: "v3", description: "d", body: "Moving to DB storage."
    end

    result = V3::ConsolidationAgent.consolidate!(chat: chat, boundary: 15)
    assert_equal 1, result[:saves_count]

    memory = Memory.find_by!(type_tag: "project", slug: "v3")
    assert_equal chat.id,         memory.created_by_chat_id
    assert_equal boundary_msg.id, memory.created_by_message_id
  end
end
