class Message < ApplicationRecord
  acts_as_message
  has_many_attached :attachments

  has_many :created_memories,      class_name: "Memory", foreign_key: "created_by_message_id",      dependent: :nullify
  has_many :last_updated_memories, class_name: "Memory", foreign_key: "last_updated_by_message_id", dependent: :nullify
end
