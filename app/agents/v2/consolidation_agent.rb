module V2
  class ConsolidationAgent < RubyLLM::Agent
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v2/consolidation_agent.prompt.md")).freeze

    tools do
      [V2::Tools::SaveMemory.new, V2::Tools::DeleteMemory.new]
    end
  end
end
