require "test_helper"

class V4::ConsolidationAgentTest < ActiveSupport::TestCase
  setup do
    @chat  = Chat.create!(version: "v4")
    @store = V3::MemoryStore.new
  end

  teardown { RubyLLMStub.reset_consolidation!(V4::ConsolidationAgent) }

  test "build_context splits memories into touched (full bodies) and untouched (index only)" do
    user_msg = @chat.messages.create!(role: "user", content: "hello")

    @store.upsert(:user, "touched", description: "T", body: "TOUCHED_BODY",
                  provenance: {chat_id: @chat.id, message_id: user_msg.id})
    @store.upsert(:project, "otherslug", description: "OTHER", body: "UNTOUCHED_BODY",
                  provenance: nil)

    context = V4::ConsolidationAgent.build_context(chat: @chat, boundary_user_count: 1)

    assert_includes context[:touched_memories_full],  "TOUCHED_BODY"
    refute_includes context[:touched_memories_full],  "UNTOUCHED_BODY"

    assert_includes context[:untouched_memory_index], "otherslug"
    assert_includes context[:untouched_memory_index], "OTHER"
    refute_includes context[:untouched_memory_index], "UNTOUCHED_BODY"
    refute_includes context[:untouched_memory_index], "- touched"
  end

  test "tools list includes LoadMemory, SaveMemory, DeleteMemory" do
    tools_proc = V4::ConsolidationAgent.tools
    tools_array = tools_proc.is_a?(Proc) ? tools_proc.call : Array(tools_proc)
    tool_classes = tools_array.map(&:class)

    assert_includes tool_classes, V4::Tools::LoadMemory
    assert_includes tool_classes, V3::Tools::SaveMemory
    assert_includes tool_classes, V3::Tools::DeleteMemory
  end

  test "consolidate! propagates RubyLLM::Error (no rescue)" do
    @chat.messages.create!(role: "user", content: "hi")

    RubyLLM.stubs(:chat).raises(RubyLLM::Error.new("boom"))

    assert_raises(RubyLLM::Error) do
      V4::ConsolidationAgent.consolidate!(chat: @chat, boundary_user_count: 1)
    end
  end

  test "consolidate! aggregates tool results into counts" do
    @chat.messages.create!(role: "user", content: "hi")
    @store.upsert(:user,    "role",     description: "old", body: "old", provenance: nil)
    @store.upsert(:project, "obsolete", description: "o",   body: "o",   provenance: nil)

    RubyLLMStub.script_consolidation(V4::ConsolidationAgent) do |turn|
      turn.tool_call V3::Tools::SaveMemory,   type: "user",    slug: "newone",   description: "d", body: "b"
      turn.tool_call V3::Tools::SaveMemory,   type: "user",    slug: "role",     description: "d", body: "updated"
      turn.tool_call V3::Tools::DeleteMemory, type: "project", slug: "obsolete"
    end

    result = V4::ConsolidationAgent.consolidate!(chat: @chat, boundary_user_count: 1)

    assert_equal 1, result[:saves_count]
    assert_equal 1, result[:updates_count]
    assert_equal 1, result[:deletes_count]
  end
end
