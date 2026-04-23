require "test_helper"

class V2::ChatAgentTest < ActiveSupport::TestCase
  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V2::ChatAgent.chat_kwargs[:model]
  end

  test "persists chats through the Chat model" do
    assert_equal Chat, V2::ChatAgent.chat_model
  end

  test "exposes V2 memory tools" do
    tool_definition = V2::ChatAgent.tools
    tools = tool_definition.is_a?(Proc) ? tool_definition.call : tool_definition
    tool_classes = Array(tools).map(&:class)
    assert_includes tool_classes, V2::Tools::SaveMemory
    assert_includes tool_classes, V2::Tools::DeleteMemory
  end

  test "instructions reference the consolidation pass" do
    proc_or_text = V2::ChatAgent.instructions
    rendered = proc_or_text.is_a?(Proc) ? proc_or_text.call : proc_or_text
    assert_match(/consolidation/i, rendered)
    assert_match(/15/, rendered)
  end
end
