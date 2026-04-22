module V1
  class ChatAgent < RubyLLM::Agent
    chat_model Chat
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v1/chat_agent.prompt.md")).freeze

    instructions -> {
      format(PROMPT_TEMPLATE,
        current_date: Date.current.iso8601,
        memories: V1::MemoryStore.new.render_for_prompt
      )
    }

    tools do
      [V1::Tools::SaveMemory.new, V1::Tools::DeleteMemory.new]
    end
  end
end
