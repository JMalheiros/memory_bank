class Chat < ApplicationRecord
  acts_as_chat
  has_many :consolidation_events, dependent: :destroy
end
