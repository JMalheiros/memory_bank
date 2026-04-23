require "test_helper"

class V2::ConsolidateMemoriesJobTest < ActiveJob::TestCase
  include MemoryStoreHelper

  setup do
    Turbo::StreamsChannel.stubs(:broadcast_append_to)
    Turbo::StreamsChannel.stubs(:broadcast_replace_to)
  end

  teardown { RubyLLMStub.reset_consolidation!(V2::ConsolidationAgent) }

  test "creates ConsolidationEvent with correct counts" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "Senior engineer"
      end

      assert_difference -> { ConsolidationEvent.count }, 1 do
        V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
      end

      event = ConsolidationEvent.last
      assert_equal chat.id, event.chat_id
      assert_equal 15,      event.user_message_count
      assert_equal 1,       event.saves_count
      assert_equal 0,       event.updates_count
      assert_equal 0,       event.deletes_count
      assert_nil            event.error
      assert_equal 1,       event.summary_operations.size
    end
  end

  test "is idempotent on (chat_id, boundary) when no error" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")
      ConsolidationEvent.create!(chat: chat, user_message_count: 15)

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) { |t| }

      assert_no_difference -> { ConsolidationEvent.count } do
        V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
      end
    end
  end

  test "no-ops when chat has been deleted" do
    with_tmp_memory_root do
      assert_nothing_raised do
        V2::ConsolidateMemoriesJob.perform_now(chat_id: 999_999, boundary_user_count: 15)
      end
      assert_equal 0, ConsolidationEvent.count
    end
  end

  test "records error when ConsolidationAgent raises" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")
      V2::ConsolidationAgent.stubs(:consolidate!).raises(RubyLLM::Error.new("boom"))

      V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

      event = ConsolidationEvent.find_by!(chat_id: chat.id, user_message_count: 15)
      assert_equal "boom", event.error
      assert_equal 0, event.saves_count
    end
  end

  test "retries by overwriting a prior errored event" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")
      ConsolidationEvent.create!(chat: chat, user_message_count: 15, error: "previous failure")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "b"
      end

      V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

      event = ConsolidationEvent.find_by!(chat_id: chat.id, user_message_count: 15)
      assert_nil   event.error
      assert_equal 1, event.saves_count
    end
  end

  test "broadcasts consolidation chip append and memories-panel replace" do
    with_tmp_memory_root do
      chat = Chat.create!(version: "v2")

      RubyLLMStub.script_consolidation(V2::ConsolidationAgent) do |t|
        t.tool_call V2::Tools::SaveMemory, type: "user", slug: "role",
                    description: "d", body: "b"
      end

      Turbo::StreamsChannel.expects(:broadcast_append_to).with(
        "chat_#{chat.id}", has_entries(target: "messages", partial: "v2/chats/consolidation_chip")
      ).once
      Turbo::StreamsChannel.expects(:broadcast_replace_to).with(
        "chat_#{chat.id}", has_entries(target: "memories-panel", partial: "v2/memories/panel")
      ).once

      V2::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
    end
  end
end
