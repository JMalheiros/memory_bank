require "test_helper"

class V3::ConsolidationAgentTest < ActiveSupport::TestCase
  setup do
    @chat = Chat.create!(version: "v3")
    1.upto(15) do |i|
      @chat.messages.create!(role: "user",      content: "u#{i}")
      @chat.messages.create!(role: "assistant", content: "a#{i}")
    end
  end

  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V3::ConsolidationAgent.chat_kwargs[:model]
  end

  test "registers SaveMemory and DeleteMemory" do
    tools = V3::ConsolidationAgent.tools.is_a?(Proc) ? V3::ConsolidationAgent.tools.call : Array(V3::ConsolidationAgent.tools)
    tool_classes = tools.map(&:class)
    assert_includes tool_classes, V3::Tools::SaveMemory
    assert_includes tool_classes, V3::Tools::DeleteMemory
  end

  test "build_context resolves the boundary message at position boundary_user_count" do
    context = V3::ConsolidationAgent.build_context(chat: @chat, boundary: 15)
    assert_equal 15, context[:boundary]
    assert_includes context[:transcript], "u15"
    assert_includes context[:transcript], "u1"
    # Memory state section is present even when empty
    assert_includes context[:memory_state], "## user"
  end

  test "boundary_message is the Nth user message (not the newest)" do
    # Add two more user messages after the 15th boundary was reached.
    @chat.messages.create!(role: "user", content: "u16")
    @chat.messages.create!(role: "user", content: "u17")

    boundary_message = V3::ConsolidationAgent.boundary_message(chat: @chat, boundary: 15)
    assert_equal "u15", boundary_message.content
  end

  test "touched_memories_for_window lists only rows updated/created by window messages" do
    window_ids = @chat.messages.where(role: "user").order(:id).pluck(:id)
    in_window_msg  = Message.find(window_ids[3])
    out_window_msg = @chat.messages.create!(role: "user", content: "unrelated")

    in_memory  = Memory.create!(type_tag: "user", slug: "in",  description: "d", body: "b",
                                created_by_chat: @chat, created_by_message: in_window_msg,
                                last_updated_by_chat: @chat, last_updated_by_message: in_window_msg)
    out_memory = Memory.create!(type_tag: "user", slug: "out", description: "d", body: "b",
                                created_by_chat: @chat, created_by_message: out_window_msg,
                                last_updated_by_chat: @chat, last_updated_by_message: out_window_msg)

    touched = V3::ConsolidationAgent.touched_memories_for_window(chat: @chat, boundary: 15)
    assert_includes   touched, in_memory
    refute_includes   touched, out_memory
  end
end
