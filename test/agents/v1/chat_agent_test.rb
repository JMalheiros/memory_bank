require "test_helper"

class V1::ChatAgentTest < ActiveSupport::TestCase
  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V1::ChatAgent.chat_kwargs[:model]
  end

  test "persists chats through the Chat model" do
    assert_equal Chat, V1::ChatAgent.chat_model
  end

  test "exposes both memory tools" do
    tool_definition = V1::ChatAgent.tools
    tools = tool_definition.is_a?(Proc) ? tool_definition.call : tool_definition
    tool_classes = Array(tools).map(&:class)
    assert_includes tool_classes, V1::Tools::SaveMemory
    assert_includes tool_classes, V1::Tools::DeleteMemory
  end

  test "renders instructions with memories and current date interpolated" do
    proc_or_text = V1::ChatAgent.instructions
    rendered = proc_or_text.is_a?(Proc) ? proc_or_text.call : proc_or_text
    assert_includes rendered, "Memory Bank"
    assert_includes rendered, Date.current.iso8601
    assert_includes rendered, "## user"
  end
end
