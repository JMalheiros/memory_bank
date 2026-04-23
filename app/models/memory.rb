class Memory < ApplicationRecord
  TYPES = %w[user feedback project reference].freeze

  belongs_to :created_by_chat,         class_name: "Chat",    optional: true
  belongs_to :created_by_message,      class_name: "Message", optional: true
  belongs_to :last_updated_by_chat,    class_name: "Chat",    optional: true
  belongs_to :last_updated_by_message, class_name: "Message", optional: true

  validates :type_tag,    presence: true, inclusion: {in: TYPES}
  validates :slug,        presence: true, length: {maximum: 64},  uniqueness: {scope: :type_tag}
  validates :description, presence: true, length: {maximum: 140}
  validates :body,        presence: true
end
