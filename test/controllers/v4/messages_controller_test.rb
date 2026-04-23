require "test_helper"

class V4::MessagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @chat = Chat.create!(version: "v4")
  end

  teardown { RubyLLMStub.reset!(V4::ChatAgent) }

  test "dispatches to V4::ChatAgent and renders Turbo stream response" do
    RubyLLMStub.script(V4::ChatAgent) do |turn|
      turn.reply "hello back"
    end

    post v4_chat_messages_path(@chat),
         params: {content: "hi"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_response :success
    assert_match(/hello back/, @response.body)
  end

  test "does NOT enqueue consolidation before 15th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |turn| turn.reply "ok" }
    13.times { |i| @chat.messages.create!(role: "user", content: "u#{i}") }

    assert_no_enqueued_jobs only: V4::ConsolidateMemoriesJob do
      post v4_chat_messages_path(@chat),
           params: {content: "fourteenth"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "enqueues consolidation on the 15th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |turn| turn.reply "ok" }
    14.times { |i| @chat.messages.create!(role: "user", content: "u#{i}") }

    assert_enqueued_with(
      job: V4::ConsolidateMemoriesJob,
      args: [{chat_id: @chat.id, boundary_user_count: 15}]
    ) do
      post v4_chat_messages_path(@chat),
           params: {content: "fifteenth"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "does NOT enqueue on the 16th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |turn| turn.reply "ok" }
    15.times { |i| @chat.messages.create!(role: "user", content: "u#{i}") }

    assert_no_enqueued_jobs only: V4::ConsolidateMemoriesJob do
      post v4_chat_messages_path(@chat),
           params: {content: "sixteenth"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "enqueues again on the 30th user message" do
    RubyLLMStub.script(V4::ChatAgent) { |turn| turn.reply "ok" }
    29.times { |i| @chat.messages.create!(role: "user", content: "u#{i}") }

    assert_enqueued_with(
      job: V4::ConsolidateMemoriesJob,
      args: [{chat_id: @chat.id, boundary_user_count: 30}]
    ) do
      post v4_chat_messages_path(@chat),
           params: {content: "thirtieth"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end
end
