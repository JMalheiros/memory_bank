module V2
  class ConsolidateMemoriesJob < ApplicationJob
    queue_as :default
    discard_on RubyLLM::Error

    def perform(chat_id:, boundary_user_count:)
      chat = Chat.find_by(id: chat_id)
      return unless chat

      existing = ConsolidationEvent.find_by(chat_id: chat.id, user_message_count: boundary_user_count)
      return if existing && existing.error.blank?
      existing&.destroy

      result = V2::ConsolidationAgent.consolidate!(chat: chat, boundary: boundary_user_count)

      ConsolidationEvent.create!(
        chat:               chat,
        user_message_count: boundary_user_count,
        saves_count:        result[:saves_count],
        updates_count:      result[:updates_count],
        deletes_count:      result[:deletes_count],
        summary_operations: result[:summary_operations]
      )
    end
  end
end
