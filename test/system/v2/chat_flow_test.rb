require "application_system_test_case"

class V2::ChatFlowTest < ApplicationSystemTestCase
  include MemoryStoreHelper
  include ActiveJob::TestHelper

  teardown do
    RubyLLMStub.reset!(V2::ChatAgent)
    RubyLLMStub.reset_consolidation!(V2::ConsolidationAgent)
  end

  test "fifteenth user message triggers consolidation and renders the chip" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }
      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "Senior Ruby engineer"
      end

      visit "/v2/chats"
      click_button "New chat"

      # Send 14 user messages — no consolidation yet.
      14.times do |i|
        fill_in "content", with: "message #{i}"
        click_button "Send"
      end
      refute_selector ".consolidation-chip"

      # Perform the enqueued job synchronously so rack_test can assert on the DOM.
      perform_enqueued_jobs do
        fill_in "content", with: "message 15"
        click_button "Send"
      end

      # The chip doesn't arrive via an actual Action Cable pipe under rack_test,
      # but the ConsolidationEvent row was created — reloading the page renders it
      # through ChatsController#show's @timeline. Use the driver directly to skip
      # Turbo's cable-stream-connected assertion (JS-only; rack_test can't satisfy it).
      page.driver.visit current_url
      assert_selector ".consolidation-chip", text: "Memory consolidated at message 15"
      assert_selector ".memory-entry",       text: "role"
    end
  end
end
