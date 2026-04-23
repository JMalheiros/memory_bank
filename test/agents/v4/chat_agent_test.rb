require "test_helper"

class V4::ChatAgentTest < ActiveSupport::TestCase
  test "tools list includes LoadMemory plus V3 SaveMemory and DeleteMemory" do
    tools_proc = V4::ChatAgent.tools
    tools_array = tools_proc.is_a?(Proc) ? tools_proc.call : Array(tools_proc)
    tool_classes = tools_array.map(&:class)

    assert_includes tool_classes, V4::Tools::LoadMemory
    assert_includes tool_classes, V3::Tools::SaveMemory
    assert_includes tool_classes, V3::Tools::DeleteMemory
  end

  test "system prompt interpolates the lean index, not full bodies" do
    V3::MemoryStore.new.upsert(
      :user, "role",
      description: "Senior developer",
      body:        "FULL_BODY_CONTENT_SHOULD_NOT_APPEAR",
      provenance:  nil
    )

    instructions_proc = V4::ChatAgent.instructions
    rendered = instructions_proc.is_a?(Proc) ? instructions_proc.call : instructions_proc.to_s

    assert_includes rendered, "role"
    assert_includes rendered, "Senior developer"
    refute_includes rendered, "FULL_BODY_CONTENT_SHOULD_NOT_APPEAR"
  end

  test "system prompt contains the 'Reading memories' guidance" do
    instructions_proc = V4::ChatAgent.instructions
    rendered = instructions_proc.is_a?(Proc) ? instructions_proc.call : instructions_proc.to_s

    assert_includes rendered, "Reading memories"
    assert_includes rendered, "load_memory"
    assert_includes rendered, "Do not answer from the description alone"
  end
end
