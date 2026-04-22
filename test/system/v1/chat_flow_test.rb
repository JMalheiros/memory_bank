require "application_system_test_case"

class V1::ChatFlowTest < ApplicationSystemTestCase
  include MemoryStoreHelper

  teardown { RubyLLMStub.reset!(V1::ChatAgent) }

  test "sending a message that triggers save_memory updates the UI end to end" do
    with_tmp_memory_root do
      RubyLLMStub.script(V1::ChatAgent) do |t|
        t.tool_call V1::Tools::SaveMemory,
                    type: "user", slug: "role",
                    description: "Senior Ruby engineer", body: "Works at CM42."
        t.reply "Got it — saved that to your user memories."
      end

      visit "/v1/chats"
      click_button "New chat"

      fill_in "content", with: "Hi, I'm a senior Ruby engineer at CM42."
      click_button "Send"

      assert_selector ".message.user",      text: "Hi, I'm a senior Ruby engineer at CM42."
      assert_selector ".message.assistant", text: "Got it — saved that to your user memories."
      assert_selector ".memory-entry",      text: "role"
    end
  end
end
