require "application_system_test_case"

class V4::ChatFlowTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper

  teardown do
    RubyLLMStub.reset!(V4::ChatAgent)
    RubyLLMStub.reset_consolidation!(V4::ConsolidationAgent)
  end

  test "inline save writes provenance and appears in the memories panel" do
    RubyLLMStub.script(V4::ChatAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "user", slug: "role",
                  description: "Senior Ruby engineer", body: "Works at CM42."
      t.reply "Got it — saved that to your user memories."
    end

    visit "/v4/chats"
    click_button "New chat"

    fill_in "content", with: "Hi, I'm a senior Ruby engineer at CM42."
    click_button "Send"

    assert_selector ".message.user",      text: "Hi, I'm a senior Ruby engineer at CM42."
    assert_selector ".message.assistant", text: "Got it — saved that to your user memories."
    assert_selector ".memory-entry",      text: "role"
    assert_selector ".memory-provenance", text: "Created in"
  end

  test "load_memory tool call appears in the transcript" do
    V3::MemoryStore.new.upsert(
      :user, "role",
      description: "Senior developer",
      body:        "The user is a senior developer at CM42.",
      provenance:  nil
    )

    RubyLLMStub.script(V4::ChatAgent) do |t|
      t.tool_call V4::Tools::LoadMemory, type: "user", slug: "role"
      t.reply "I remembered: senior dev at CM42."
    end

    visit "/v4/chats"
    click_button "New chat"
    fill_in "content", with: "tell me about me"
    click_button "Send"

    assert_selector ".message.assistant", text: "I remembered: senior dev at CM42."

    chat = Chat.where(version: "v4").last
    assert chat.messages.flat_map(&:tool_calls).any? { |tc| tc.name.to_s.include?("load_memory") },
           "expected a load_memory tool call in the transcript"
  end

  test "consolidation chip appears after the 15th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |t| t.reply "ok" }
    RubyLLMStub.script_consolidation(V4::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory,
                  type: "project", slug: "v4",
                  description: "Ship V4", body: "Lean index + load_memory."
    end

    visit "/v4/chats"
    click_button "New chat"

    perform_enqueued_jobs do
      15.times do |i|
        fill_in "content", with: "message #{i + 1}"
        click_button "Send"
      end
    end

    assert_selector ".consolidation-chip", text: "Memory consolidated at message 15"
    assert_selector ".memory-entry",       text: "v4"
  end
end
