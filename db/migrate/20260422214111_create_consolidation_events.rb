class CreateConsolidationEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :consolidation_events do |t|
      t.references :chat, null: false, foreign_key: true
      t.integer    :user_message_count, null: false
      t.integer    :saves_count,        null: false, default: 0
      t.integer    :updates_count,      null: false, default: 0
      t.integer    :deletes_count,      null: false, default: 0
      t.json       :summary_operations, null: false, default: []
      t.text       :error
      t.timestamps
    end
    add_index :consolidation_events, [:chat_id, :user_message_count], unique: true
    add_index :consolidation_events, [:chat_id, :created_at]
  end
end
