module V3
  class ChatAgent < RubyLLM::Agent
    chat_model Chat
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v3/chat_agent.prompt.md")).freeze

    instructions -> {
      format(PROMPT_TEMPLATE,
        current_date: Date.current.iso8601,
        memories:     V3::MemoryStore.new.render_for_prompt
      )
    }

    tools do
      runtime_chat = chat
      [
        V3::Tools::SaveMemory.new(provenance: -> {
          latest_message = runtime_chat.messages.where(role: "user").order(:id).last
          {chat_id: runtime_chat.id, message_id: latest_message&.id}
        }),
        V3::Tools::DeleteMemory.new
      ]
    end

    def self.find(id, **kwargs)
      record = super
      agent  = allocate
      agent.instance_variable_set(:@chat, record.to_llm)
      agent
    end
  end
end
