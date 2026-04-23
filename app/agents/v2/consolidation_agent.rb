module V2
  class ConsolidationAgent < RubyLLM::Agent
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v2/consolidation_agent.prompt.md")).freeze

    tools do
      [V2::Tools::SaveMemory.new, V2::Tools::DeleteMemory.new]
    end

    # Public entry point used by V2::ConsolidateMemoriesJob.
    # Returns a Hash: {saves_count:, updates_count:, deletes_count:, summary_operations:}.
    # Raises RubyLLM::Error on LLM failures; the job catches and records the error.
    #
    # Test doubles replace this method via RubyLLMStub.script_consolidation.
    def self.consolidate!(chat:, boundary:)
      context     = build_context(chat: chat, boundary: boundary)
      system_text = format(PROMPT_TEMPLATE,
        boundary:     context[:boundary],
        memory_state: context[:memory_state],
        transcript:   context[:transcript],
        inline_ops:   context[:inline_ops]
      )

      tool_results = []
      tools_array  = tools.is_a?(Proc) ? tools.call : Array(tools)

      llm_chat = RubyLLM.chat(model: chat_kwargs[:model])
        .with_instructions(system_text)
        .with_tools(*tools_array)

      llm_chat.on_tool_result { |result| tool_results << result }
      llm_chat.ask("Run the consolidation now.")

      aggregate(tool_results)
    end

    def self.build_context(chat:, boundary:)
      window = window_messages(chat, count: 15)

      {
        boundary:     boundary,
        memory_state: V1::MemoryStore.new.render_for_prompt,
        transcript:   render_transcript(window),
        inline_ops:   render_inline_ops(window)
      }
    end

    def self.window_messages(chat, count:)
      # Find the last `count` user messages and take all messages from the oldest of those onward.
      user_ids = chat.messages.where(role: "user").order(:created_at).last(count).map(&:id)
      return [] if user_ids.empty?
      start_id = user_ids.first
      chat.messages.where("id >= ?", start_id).order(:created_at).to_a
    end

    def self.render_transcript(messages)
      messages
        .reject { |m| m.role == "tool" }
        .map { |m| "#{m.role}: #{m.content.to_s.strip}" }
        .join("\n\n")
    end

    def self.render_inline_ops(messages)
      lines = messages.flat_map(&:tool_calls).compact.map do |tc|
        args = tc.arguments.is_a?(Hash) ? tc.arguments : {}
        "#{tc.name}(#{args.inspect})"
      end
      lines.empty? ? "(none)" : lines.join("\n")
    end

    def self.aggregate(results)
      saves = results.count { |r| r[:ok] && r[:created] == true }
      updates = results.count { |r| r[:ok] && r[:created] == false && !r[:skipped] && r.key?(:created) }
      deletes = results.count { |r| r[:ok] && !r.key?(:created) }  # delete_memory shape: {ok:, type:, slug:}

      operations = results.select { |r| r[:ok] }.map do |r|
        op = if r.key?(:created)
          r[:skipped] ? nil : (r[:created] ? "save" : "update")
        else
          "delete"
        end
        op && {op: op, type: r[:type], slug: r[:slug]}
      end.compact

      {
        saves_count:        saves,
        updates_count:      updates,
        deletes_count:      deletes,
        summary_operations: operations
      }
    end
  end
end
