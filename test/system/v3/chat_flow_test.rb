require "application_system_test_case"

class V3::ChatFlowTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper

  teardown do
    RubyLLMStub.reset!(V3::ChatAgent)
    RubyLLMStub.reset_consolidation!(V3::ConsolidationAgent)
  end

  test "inline save writes provenance and renders the caption with a chat link" do
    RubyLLMStub.script(V3::ChatAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "user", slug: "role",
                  description: "Senior Ruby engineer", body: "Works at CM42."
      t.reply "Got it — saved that to your user memories."
    end

    visit "/v3/chats"
    click_button "New chat"

    fill_in "content", with: "Hi, I'm a senior Ruby engineer at CM42."
    click_button "Send"

    assert_selector ".message.user",      text: "Hi, I'm a senior Ruby engineer at CM42."
    assert_selector ".message.assistant", text: "Got it — saved that to your user memories."
    assert_selector ".memory-entry",      text: "role"
    assert_selector ".memory-provenance", text: "Created in"
  end

  test "consolidation chip appears after the 15th user message" do
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }
    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "project", slug: "v3",
                  description: "Ship V3", body: "Moving memory to DB."
    end

    visit "/v3/chats"
    click_button "New chat"

    perform_enqueued_jobs do
      15.times do |i|
        fill_in "content", with: "message #{i + 1}"
        click_button "Send"
      end
    end

    assert_selector ".consolidation-chip", text: "Memory consolidated at message 15"
    assert_selector ".memory-entry",       text: "v3"
  end
end
