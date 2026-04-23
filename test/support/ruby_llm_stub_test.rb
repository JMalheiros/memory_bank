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

class RubyLLMStubConsolidationTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  teardown { RubyLLMStub.reset_consolidation!(V2::ConsolidationAgent) }

  test "script_consolidation runs scripted tool calls and returns aggregated counts" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "old", description: "d", body: "stale")
      chat = Chat.create!(version: "v2")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "Senior Ruby engineer", body: "Works at CM42."
        t.tool_call V2::Tools::DeleteMemory, type: "user", slug: "old"
      end

      result = V2::ConsolidationAgent.consolidate!(chat: chat, boundary: 15)

      assert_equal 1, result[:saves_count]
      assert_equal 0, result[:updates_count]
      assert_equal 1, result[:deletes_count]
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
      assert_nil V1::MemoryStore.new.find(:user, "old")

      ops = result[:summary_operations]
      assert_equal 2, ops.size
      assert(ops.any? { |o| o[:op] == "save"   && o[:slug] == "role" })
      assert(ops.any? { |o| o[:op] == "delete" && o[:slug] == "old"  })
    end
  end
end
