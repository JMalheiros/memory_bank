require "test_helper"

class V3::MessagesControllerTest < ActionDispatch::IntegrationTest
  teardown { RubyLLMStub.reset!(V3::ChatAgent) }

  test "create persists user and assistant messages and renders Turbo Stream" do
    chat = Chat.create!(version: "v3")
    RubyLLMStub.script(V3::ChatAgent) do |t|
      t.reply "ok"
    end

    post v3_chat_messages_path(chat), params: {content: "hello"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_response :success
    assert_match "hello", response.body
    assert_match "ok",    response.body
    assert_equal 2, chat.messages.reload.count
  end

  test "assigns chat title on first message" do
    chat = Chat.create!(version: "v3")
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }

    post v3_chat_messages_path(chat), params: {content: "quick brown fox"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_equal "quick brown fox", chat.reload.title
  end

  test "enqueues ConsolidateMemoriesJob on the 15th user message" do
    chat = Chat.create!(version: "v3")
    14.times { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }

    assert_enqueued_with(job: V3::ConsolidateMemoriesJob, args: [{chat_id: chat.id, boundary_user_count: 15}]) do
      post v3_chat_messages_path(chat), params: {content: "msg 15"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "does not enqueue on the 16th user message" do
    chat = Chat.create!(version: "v3")
    15.times { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }

    assert_no_enqueued_jobs(only: V3::ConsolidateMemoriesJob) do
      post v3_chat_messages_path(chat), params: {content: "msg 16"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "enqueues again on the 30th user message" do
    chat = Chat.create!(version: "v3")
    29.times { |i| chat.messages.create!(role: "user", content: "u#{i}") }
    RubyLLMStub.script(V3::ChatAgent) { |t| t.reply "ok" }

    assert_enqueued_with(job: V3::ConsolidateMemoriesJob, args: [{chat_id: chat.id, boundary_user_count: 30}]) do
      post v3_chat_messages_path(chat), params: {content: "msg 30"},
           headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
  end

  test "renders error Turbo Stream on RubyLLM::Error" do
    chat = Chat.create!(version: "v3")
    V3::ChatAgent.stubs(:find).raises(RubyLLM::Error.new("down"))

    post v3_chat_messages_path(chat), params: {content: "hi"},
         headers: {"Accept" => "text/vnd.turbo-stream.html"}

    assert_response :service_unavailable
    assert_match "Gemini request failed", response.body
  end
end
