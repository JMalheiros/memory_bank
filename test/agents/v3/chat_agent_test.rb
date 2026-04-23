require "test_helper"

class V3::ChatAgentTest < ActiveSupport::TestCase
  test "uses gemini-2.5-flash" do
    assert_equal "gemini-2.5-flash", V3::ChatAgent.chat_kwargs[:model]
  end

  test "registers SaveMemory and DeleteMemory" do
    chat  = Chat.create!(version: "v3")
    agent = V3::ChatAgent.find(chat.id)
    tool_classes = agent.tools.values.map(&:class)
    assert_includes tool_classes, V3::Tools::SaveMemory
    assert_includes tool_classes, V3::Tools::DeleteMemory
  end

  test "SaveMemory provenance lambda resolves to the chat's latest user message" do
    chat    = Chat.create!(version: "v3")
    message = chat.messages.create!(role: "user", content: "hi")

    agent   = V3::ChatAgent.find(chat.id)
    save    = agent.tools.values.detect { |t| t.is_a?(V3::Tools::SaveMemory) }
    prov    = save.instance_variable_get(:@provenance).call

    assert_equal chat.id,    prov[:chat_id]
    assert_equal message.id, prov[:message_id]
  end

  test "renders current memories into the system prompt" do
    Memory.create!(type_tag: "user", slug: "role", description: "Senior engineer", body: "Works at CM42.")
    chat  = Chat.create!(version: "v3")
    agent = V3::ChatAgent.find(chat.id)
    prompt = agent.chat.messages.find { |m| m.role == :system }&.content.to_s
    assert_includes prompt, "Senior engineer"
    assert_includes prompt, "Works at CM42."
  end
end
