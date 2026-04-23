require "test_helper"

class V2::MessagesControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper
  include ActiveJob::TestHelper

  setup { @chat = Chat.create!(version: "v2") }

  teardown { RubyLLMStub.reset!(V2::ChatAgent) }

  test "create persists user message and renders turbo stream" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }

      post "/v2/chats/#{@chat.id}/messages",
           params: { content: "hello" },
           as: :turbo_stream

      assert_response :success
      assert_match 'turbo-stream action="append"', response.body
    end
  end

  test "does not enqueue ConsolidateMemoriesJob before the 15th user message" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }

      assert_no_enqueued_jobs(only: V2::ConsolidateMemoriesJob) do
        14.times do |i|
          post "/v2/chats/#{@chat.id}/messages",
               params: { content: "msg #{i}" }, as: :turbo_stream
        end
      end
    end
  end

  test "enqueues ConsolidateMemoriesJob on the 15th user message with correct args" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }

      14.times do |i|
        post "/v2/chats/#{@chat.id}/messages",
             params: { content: "msg #{i}" }, as: :turbo_stream
      end

      assert_enqueued_with(
        job:  V2::ConsolidateMemoriesJob,
        args: [{chat_id: @chat.id, boundary_user_count: 15}]
      ) do
        post "/v2/chats/#{@chat.id}/messages",
             params: { content: "message 15" }, as: :turbo_stream
      end
    end
  end

  test "enqueues again at the 30th user message" do
    with_tmp_memory_root do
      RubyLLMStub.script(V2::ChatAgent) { |t| t.reply "ok" }

      15.times { post "/v2/chats/#{@chat.id}/messages", params: { content: "m" }, as: :turbo_stream }

      14.times { post "/v2/chats/#{@chat.id}/messages", params: { content: "m" }, as: :turbo_stream }

      assert_enqueued_with(
        job:  V2::ConsolidateMemoriesJob,
        args: [{chat_id: @chat.id, boundary_user_count: 30}]
      ) do
        post "/v2/chats/#{@chat.id}/messages", params: { content: "m" }, as: :turbo_stream
      end
    end
  end
end
