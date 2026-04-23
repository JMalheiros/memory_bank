class CreateMemories < ActiveRecord::Migration[8.1]
  def change
    create_table :memories do |t|
      t.string  :type_tag,    null: false
      t.string  :slug,        null: false, limit: 64
      t.string  :description, null: false, limit: 140
      t.text    :body,        null: false

      t.references :created_by_chat,         foreign_key: { to_table: :chats },    null: true
      t.references :created_by_message,      foreign_key: { to_table: :messages }, null: true
      t.references :last_updated_by_chat,    foreign_key: { to_table: :chats },    null: true
      t.references :last_updated_by_message, foreign_key: { to_table: :messages }, null: true

      t.timestamps
    end

    add_index :memories, [:type_tag, :slug], unique: true
    add_index :memories, :type_tag
  end
end
