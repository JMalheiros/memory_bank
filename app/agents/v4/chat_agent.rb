module V4
  class ChatAgent < RubyLLM::Agent
    chat_model Chat
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v4/chat_agent.prompt.md")).freeze

    instructions -> {
      format(PROMPT_TEMPLATE,
        current_date: Date.current.iso8601,
        memory_index: V3::MemoryStore.new.render_index_for_prompt
      )
    }

    tools do
      runtime_chat = chat
      [
        V4::Tools::LoadMemory.new,
        V3::Tools::SaveMemory.new(
          provenance: -> {
            {
              chat_id:    runtime_chat&.id,
              message_id: runtime_chat&.messages&.where(role: "user")&.order(:id)&.last&.id
            }
          }
        ),
        V3::Tools::DeleteMemory.new
      ]
    end
  end
end
