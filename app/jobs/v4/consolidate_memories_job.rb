module V4
  class ConsolidateMemoriesJob < ApplicationJob
    queue_as :default
    discard_on RubyLLM::Error

    def perform(chat_id:, boundary_user_count:)
      chat = Chat.find_by(id: chat_id)
      return unless chat

      existing = ConsolidationEvent.find_by(chat_id: chat.id, user_message_count: boundary_user_count)
      return if existing && existing.error.blank?
      existing&.destroy

      begin
        result = V4::ConsolidationAgent.consolidate!(chat: chat, boundary_user_count: boundary_user_count)
        event = ConsolidationEvent.create!(
          chat:               chat,
          user_message_count: boundary_user_count,
          saves_count:        result[:saves_count],
          updates_count:      result[:updates_count],
          deletes_count:      result[:deletes_count],
          summary_operations: result[:summary_operations]
        )

        stream_name = "chat_#{chat.id}"
        Turbo::StreamsChannel.broadcast_append_to(
          stream_name,
          target:  "messages",
          partial: "v3/chats/consolidation_chip",
          locals:  { event: event }
        )
        Turbo::StreamsChannel.broadcast_replace_to(
          stream_name,
          target:  "memories-panel",
          partial: "v3/memories/panel",
          locals:  { memories: V3::MemoryStore.new.load_all }
        )
      rescue RubyLLM::Error => e
        Rails.logger.error("[V4::ConsolidateMemoriesJob] #{e.class}: #{e.message}")
        event = ConsolidationEvent.create!(
          chat:               chat,
          user_message_count: boundary_user_count,
          error:              e.message
        )
        Turbo::StreamsChannel.broadcast_append_to(
          "chat_#{chat.id}",
          target:  "messages",
          partial: "v3/chats/consolidation_chip",
          locals:  { event: event }
        )
      end
    end
  end
end
