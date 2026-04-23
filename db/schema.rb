# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_04_23_021820) do
  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "chats", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "model_id"
    t.string "title"
    t.datetime "updated_at", null: false
    t.string "version", default: "v1", null: false
    t.index ["model_id"], name: "index_chats_on_model_id"
    t.index ["version"], name: "index_chats_on_version"
  end

  create_table "consolidation_events", force: :cascade do |t|
    t.integer "chat_id", null: false
    t.datetime "created_at", null: false
    t.integer "deletes_count", default: 0, null: false
    t.text "error"
    t.integer "saves_count", default: 0, null: false
    t.json "summary_operations", default: [], null: false
    t.datetime "updated_at", null: false
    t.integer "updates_count", default: 0, null: false
    t.integer "user_message_count", null: false
    t.index ["chat_id", "created_at"], name: "index_consolidation_events_on_chat_id_and_created_at"
    t.index ["chat_id", "user_message_count"], name: "index_consolidation_events_on_chat_id_and_user_message_count", unique: true
    t.index ["chat_id"], name: "index_consolidation_events_on_chat_id"
  end

  create_table "memories", force: :cascade do |t|
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.integer "created_by_chat_id"
    t.integer "created_by_message_id"
    t.string "description", limit: 140, null: false
    t.integer "last_updated_by_chat_id"
    t.integer "last_updated_by_message_id"
    t.string "slug", limit: 64, null: false
    t.string "type_tag", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_chat_id"], name: "index_memories_on_created_by_chat_id"
    t.index ["created_by_message_id"], name: "index_memories_on_created_by_message_id"
    t.index ["last_updated_by_chat_id"], name: "index_memories_on_last_updated_by_chat_id"
    t.index ["last_updated_by_message_id"], name: "index_memories_on_last_updated_by_message_id"
    t.index ["type_tag", "slug"], name: "index_memories_on_type_tag_and_slug", unique: true
    t.index ["type_tag"], name: "index_memories_on_type_tag"
  end

  create_table "messages", force: :cascade do |t|
    t.integer "cache_creation_tokens"
    t.integer "cached_tokens"
    t.integer "chat_id", null: false
    t.text "content"
    t.json "content_raw"
    t.datetime "created_at", null: false
    t.integer "input_tokens"
    t.integer "model_id"
    t.integer "output_tokens"
    t.string "role", null: false
    t.text "thinking_signature"
    t.text "thinking_text"
    t.integer "thinking_tokens"
    t.integer "tool_call_id"
    t.datetime "updated_at", null: false
    t.index ["chat_id"], name: "index_messages_on_chat_id"
    t.index ["model_id"], name: "index_messages_on_model_id"
    t.index ["role"], name: "index_messages_on_role"
    t.index ["tool_call_id"], name: "index_messages_on_tool_call_id"
  end

  create_table "models", force: :cascade do |t|
    t.json "capabilities", default: []
    t.integer "context_window"
    t.datetime "created_at", null: false
    t.string "family"
    t.date "knowledge_cutoff"
    t.integer "max_output_tokens"
    t.json "metadata", default: {}
    t.json "modalities", default: {}
    t.datetime "model_created_at"
    t.string "model_id", null: false
    t.string "name", null: false
    t.json "pricing", default: {}
    t.string "provider", null: false
    t.datetime "updated_at", null: false
    t.index ["family"], name: "index_models_on_family"
    t.index ["provider", "model_id"], name: "index_models_on_provider_and_model_id", unique: true
    t.index ["provider"], name: "index_models_on_provider"
  end

  create_table "tool_calls", force: :cascade do |t|
    t.json "arguments", default: {}
    t.datetime "created_at", null: false
    t.integer "message_id", null: false
    t.string "name", null: false
    t.text "thought_signature"
    t.string "tool_call_id", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_tool_calls_on_message_id"
    t.index ["name"], name: "index_tool_calls_on_name"
    t.index ["tool_call_id"], name: "index_tool_calls_on_tool_call_id", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "chats", "models"
  add_foreign_key "consolidation_events", "chats"
  add_foreign_key "memories", "chats", column: "created_by_chat_id"
  add_foreign_key "memories", "chats", column: "last_updated_by_chat_id"
  add_foreign_key "memories", "messages", column: "created_by_message_id"
  add_foreign_key "memories", "messages", column: "last_updated_by_message_id"
  add_foreign_key "messages", "chats"
  add_foreign_key "messages", "models"
  add_foreign_key "messages", "tool_calls"
  add_foreign_key "tool_calls", "messages"
end
