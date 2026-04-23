module V3
  class ConsolidationAgent < RubyLLM::Agent
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v3/consolidation_agent.prompt.md")).freeze

    tools do
      [V3::Tools::SaveMemory.new, V3::Tools::DeleteMemory.new]
    end

    # Public entry point used by V3::ConsolidateMemoriesJob.
    # Returns {saves_count:, updates_count:, deletes_count:, summary_operations:}.
    # Raises RubyLLM::Error on LLM failures; the job catches and records.
    #
    # Test doubles replace this method via RubyLLMStub.script_consolidation.
    def self.consolidate!(chat:, boundary:)
      boundary_msg = boundary_message(chat: chat, boundary: boundary)
      context      = build_context(chat: chat, boundary: boundary)
      system_text  = format(PROMPT_TEMPLATE,
        boundary:     context[:boundary],
        memory_state: context[:memory_state],
        transcript:   context[:transcript],
        touched:      context[:touched]
      )

      provenance = -> { {chat_id: chat.id, message_id: boundary_msg&.id} }
      tools_array = [
        V3::Tools::SaveMemory.new(provenance: provenance),
        V3::Tools::DeleteMemory.new
      ]

      tool_results = []
      llm_chat = RubyLLM.chat(model: chat_kwargs[:model])
        .with_instructions(system_text)
        .with_tools(*tools_array)

      llm_chat.on_tool_result { |result| tool_results << result }
      llm_chat.ask("Run the consolidation now.")

      aggregate(tool_results)
    end

    def self.build_context(chat:, boundary:)
      {
        boundary:     boundary,
        memory_state: V3::MemoryStore.new.render_for_prompt,
        transcript:   render_transcript(window_messages(chat: chat, boundary: boundary)),
        touched:      render_touched(touched_memories_for_window(chat: chat, boundary: boundary))
      }
    end

    def self.boundary_message(chat:, boundary:)
      chat.messages.where(role: "user").order(:id).offset(boundary - 1).first
    end

    def self.window_message_ids(chat:, boundary:)
      chat.messages
          .where(role: "user")
          .order(:id)
          .offset(boundary - 15)
          .limit(15)
          .pluck(:id)
    end

    def self.window_messages(chat:, boundary:)
      ids = window_message_ids(chat: chat, boundary: boundary)
      return [] if ids.empty?
      chat.messages.where("id >= ?", ids.first).order(:id).to_a
    end

    def self.touched_memories_for_window(chat:, boundary:)
      ids = window_message_ids(chat: chat, boundary: boundary)
      return Memory.none if ids.empty?
      Memory.where(last_updated_by_message_id: ids)
            .or(Memory.where(created_by_message_id: ids))
    end

    def self.render_transcript(messages)
      messages
        .reject { |m| m.role == "tool" }
        .map { |m| "#{m.role}: #{m.content.to_s.strip}" }
        .join("\n\n")
    end

    def self.render_touched(relation)
      memories = relation.to_a
      return "(none)" if memories.empty?
      memories.map { |m| "#{m.type_tag}/#{m.slug}: #{m.description}" }.join("\n")
    end

    def self.aggregate(results)
      saves   = results.count { |r| r[:ok] && r[:created] == true }
      updates = results.count { |r| r[:ok] && r[:created] == false && !r[:skipped] && r.key?(:created) }
      deletes = results.count { |r| r[:ok] && !r.key?(:created) }

      operations = results.select { |r| r[:ok] }.map do |r|
        op = if r.key?(:created)
          r[:skipped] ? nil : (r[:created] ? "save" : "update")
        else
          "delete"
        end
        op && {op: op, type: r[:type], slug: r[:slug]}
      end.compact

      {saves_count: saves, updates_count: updates, deletes_count: deletes, summary_operations: operations}
    end
  end
end
