class AddV1FieldsToChats < ActiveRecord::Migration[8.1]
  def change
    add_column :chats, :version, :string, null: false, default: "v1"
    add_index  :chats, :version
    add_column :chats, :title, :string
  end
end
