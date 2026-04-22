require "test_helper"

class V1::MessagesControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper

  setup do
    @chat = Chat.create!(version: "v1")
  end

  teardown { RubyLLMStub.reset!(V1::ChatAgent) }

  test "create persists user message, invokes agent, triggers memory save" do
    with_tmp_memory_root do
      RubyLLMStub.script(V1::ChatAgent) do |t|
        t.tool_call V1::Tools::SaveMemory,
                    type: "user", slug: "role",
                    description: "Senior Ruby engineer", body: "Works at CM42."
        t.reply "Got it — saved that to your user memories."
      end

      post "/v1/chats/#{@chat.id}/messages",
           params: { content: "Hi, I'm a senior Ruby engineer at CM42." },
           as: :turbo_stream

      assert_response :success
      assert_match 'turbo-stream action="append"', response.body
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
    end
  end

  test "create sets chat title from first user message when title blank" do
    with_tmp_memory_root do
      RubyLLMStub.script(V1::ChatAgent) { |t| t.reply "ok" }

      post "/v1/chats/#{@chat.id}/messages",
           params: { content: "Hi there friends" },
           as: :turbo_stream

      assert_match(/Hi there friends/, @chat.reload.title.to_s)
    end
  end
end
