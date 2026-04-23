module V4
  class ConsolidationAgent < RubyLLM::Agent
    model "gemini-2.5-flash"

    PROMPT_TEMPLATE = File.read(Rails.root.join("app/agents/v4/consolidation_agent.prompt.md")).freeze

    tools do
      [
        V4::Tools::LoadMemory.new,
        V3::Tools::SaveMemory.new(provenance: -> { {chat_id: nil, message_id: nil} }),
        V3::Tools::DeleteMemory.new
      ]
    end

    def self.consolidate!(chat:, boundary_user_count:)
      context     = build_context(chat: chat, boundary_user_count: boundary_user_count)
      boundary_id = context[:boundary_message_id]

      system_text = format(PROMPT_TEMPLATE,
        boundary:               boundary_user_count,
        window_transcript:      context[:window_transcript],
        touched_memories_full:  context[:touched_memories_full],
        untouched_memory_index: context[:untouched_memory_index]
      )

      run_tools = [
        V4::Tools::LoadMemory.new,
        V3::Tools::SaveMemory.new(
          provenance: -> { {chat_id: chat.id, message_id: boundary_id} }
        ),
        V3::Tools::DeleteMemory.new
      ]

      tool_results = []
      llm_chat = RubyLLM.chat(model: chat_kwargs[:model])
        .with_instructions(system_text)
        .with_tools(*run_tools)
      llm_chat.on_tool_result { |result| tool_results << result }
      llm_chat.ask("Run the consolidation now.")

      aggregate(tool_results)
    end

    def self.build_context(chat:, boundary_user_count:)
      window_message_ids = chat.messages
                                .where(role: "user")
                                .order(:id)
                                .offset([boundary_user_count - 15, 0].max)
                                .limit(15)
                                .pluck(:id)

      boundary_message_id = chat.messages
                                 .where(role: "user")
                                 .order(:id)
                                 .offset(boundary_user_count - 1)
                                 .limit(1)
                                 .pluck(:id)
                                 .first

      touched = Memory.where(last_updated_by_message_id: window_message_ids)
                     .or(Memory.where(created_by_message_id: window_message_ids))

      store = V3::MemoryStore.new

      {
        boundary_message_id:     boundary_message_id,
        window_transcript:       render_window(chat, window_message_ids),
        touched_memories_full:   store.render_subset_for_prompt(touched),
        untouched_memory_index:  store.render_index_for_prompt(exclude_ids: touched.pluck(:id))
      }
    end

    def self.render_window(chat, user_message_ids)
      return "(no messages)" if user_message_ids.empty?

      start_id = user_message_ids.first
      chat.messages
          .where("id >= ?", start_id)
          .order(:created_at)
          .reject { |m| m.role == "tool" }
          .map    { |m| "#{m.role}: #{m.content.to_s.strip}" }
          .join("\n\n")
    end

    def self.aggregate(results)
      saves   = results.count { |r| r[:ok] && r[:created] == true }
      updates = results.count { |r| r[:ok] && r[:created] == false && !r[:skipped] && r.key?(:created) }
      deletes = results.count { |r| r[:ok] && !r.key?(:created) && !r.key?(:body) }

      operations = results.select { |r| r[:ok] }.map do |r|
        op = if r.key?(:created)
          r[:skipped] ? nil : (r[:created] ? "save" : "update")
        elsif r.key?(:body)
          nil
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
