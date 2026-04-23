class Chat < ApplicationRecord
  acts_as_chat
  has_many :consolidation_events, dependent: :destroy

  has_many :created_memories,      class_name: "Memory", foreign_key: "created_by_chat_id",      dependent: :nullify
  has_many :last_updated_memories, class_name: "Memory", foreign_key: "last_updated_by_chat_id", dependent: :nullify
end
