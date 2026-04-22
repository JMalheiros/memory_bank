class ConsolidationEvent < ApplicationRecord
  belongs_to :chat

  validates :user_message_count, presence: true, numericality: { greater_than: 0 }
  validates :user_message_count, uniqueness: { scope: :chat_id }
end
