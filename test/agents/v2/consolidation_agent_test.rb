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
end
