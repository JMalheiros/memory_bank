require "test_helper"

class V3::ConsolidateMemoriesJobTest < ActiveJob::TestCase
  setup do
    Turbo::StreamsChannel.stubs(:broadcast_append_to)
    Turbo::StreamsChannel.stubs(:broadcast_replace_to)
  end

  teardown { RubyLLMStub.reset_consolidation!(V3::ConsolidationAgent) }

  def build_chat_with_15_user_messages
    chat = Chat.create!(version: "v3")
    1.upto(15) { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    chat
  end

  test "creates ConsolidationEvent with correct counts" do
    chat = build_chat_with_15_user_messages

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory, type: "user", slug: "role",
                  description: "d", body: "Senior engineer"
    end

    assert_difference -> { ConsolidationEvent.count }, 1 do
      V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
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

  test "stamps provenance to boundary user message" do
    chat = build_chat_with_15_user_messages
    boundary_msg = chat.messages.where(role: "user").order(:id).last

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory, type: "project", slug: "x",
                  description: "d", body: "something"
    end

    V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

    memory = Memory.find_by!(type_tag: "project", slug: "x")
    assert_equal boundary_msg.id, memory.created_by_message_id
    assert_equal boundary_msg.id, memory.last_updated_by_message_id
  end

  test "is idempotent on (chat_id, boundary) when no error" do
    chat = build_chat_with_15_user_messages
    ConsolidationEvent.create!(chat: chat, user_message_count: 15)

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) { |_| }

    assert_no_difference -> { ConsolidationEvent.count } do
      V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
    end
  end

  test "no-ops when chat has been deleted" do
    assert_nothing_raised do
      V3::ConsolidateMemoriesJob.perform_now(chat_id: 999_999, boundary_user_count: 15)
    end
    assert_equal 0, ConsolidationEvent.count
  end

  test "records error when ConsolidationAgent raises" do
    chat = build_chat_with_15_user_messages
    V3::ConsolidationAgent.stubs(:consolidate!).raises(RubyLLM::Error.new("boom"))

    V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

    event = ConsolidationEvent.find_by!(chat_id: chat.id, user_message_count: 15)
    assert_equal "boom", event.error
    assert_equal 0,      event.saves_count
  end

  test "retries by overwriting a prior errored event" do
    chat = build_chat_with_15_user_messages
    ConsolidationEvent.create!(chat: chat, user_message_count: 15, error: "previous failure")

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory, type: "user", slug: "role",
                  description: "d", body: "b"
    end

    V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)

    event = ConsolidationEvent.find_by!(chat_id: chat.id, user_message_count: 15)
    assert_nil   event.error
    assert_equal 1, event.saves_count
  end

  test "broadcasts consolidation chip append and memories-panel replace" do
    chat = build_chat_with_15_user_messages

    RubyLLMStub.script_consolidation(V3::ConsolidationAgent) do |t|
      t.tool_call V3::Tools::SaveMemory, type: "user", slug: "role",
                  description: "d", body: "b"
    end

    Turbo::StreamsChannel.expects(:broadcast_append_to).with(
      "chat_#{chat.id}", has_entries(target: "messages", partial: "v3/chats/consolidation_chip")
    ).once
    Turbo::StreamsChannel.expects(:broadcast_replace_to).with(
      "chat_#{chat.id}", has_entries(target: "memories-panel", partial: "v3/memories/panel")
    ).once

    V3::ConsolidateMemoriesJob.perform_now(chat_id: chat.id, boundary_user_count: 15)
  end
end
