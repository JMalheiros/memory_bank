require "test_helper"

class V2::ConsolidationAgentTest < ActiveSupport::TestCase
  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V2::ConsolidationAgent.chat_kwargs[:model]
  end

  test "does not configure chat_model (throwaway agent)" do
    assert_nil V2::ConsolidationAgent.chat_model
  end

  test "exposes the V2 memory tools" do
    tool_definition = V2::ConsolidationAgent.tools
    tools = tool_definition.is_a?(Proc) ? tool_definition.call : tool_definition
    tool_classes = Array(tools).map(&:class)
    assert_includes tool_classes, V2::Tools::SaveMemory
    assert_includes tool_classes, V2::Tools::DeleteMemory
  end

  test "build_context returns memory_state, transcript, inline_ops, boundary" do
    # Arrange: a chat with 3 messages + one tool call by the chat agent
    chat = Chat.create!(version: "v2")
    chat.messages.create!(role: "user",      content: "Hi I'm João")
    assistant = chat.messages.create!(role: "assistant", content: "Nice to meet you.")
    assistant.tool_calls.create!(
      tool_call_id: "call_abc",
      name: "save_memory",
      arguments: {"type" => "user", "slug" => "name", "description" => "n", "body" => "João"}
    )
    chat.messages.create!(role: "user", content: "How are you?")

    context = V2::ConsolidationAgent.build_context(chat: chat, boundary: 15)

    assert_equal 15, context[:boundary]
    assert_kind_of String, context[:memory_state]
    assert_includes context[:transcript], "Hi I'm João"
    assert_includes context[:transcript], "Nice to meet you."
    assert_includes context[:inline_ops], "save_memory"
    assert_includes context[:inline_ops], "João"
  end
end
