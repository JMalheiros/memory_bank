require "test_helper"

class RubyLLMStubTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  class FakeAgent
    def self.find(_id, **_kwargs)
      raise "stub did not replace .find"
    end
  end

  teardown { RubyLLMStub.reset!(FakeAgent) }

  test "script intercepts .find and runs scripted tool calls + reply" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v1")

      RubyLLMStub.script(FakeAgent) do |t|
        t.tool_call V1::Tools::SaveMemory, type: "user", slug: "role",
                    description: "Senior Ruby engineer", body: "Works at CM42."
        t.reply "Saved."
      end

      reply = FakeAgent.find(chat.id).ask("Hi, I'm a senior Ruby engineer")
      assert_equal "Saved.", reply.content
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug

      chat.reload
      assert_equal ["user", "assistant"], chat.messages.order(:created_at).pluck(:role)
      assistant = chat.messages.order(:created_at).last
      assert_equal 1, assistant.tool_calls.size
    end
  end
end
