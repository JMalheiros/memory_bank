require "test_helper"

class MemoryTest < ActiveSupport::TestCase
  test "requires type_tag, slug, description, body" do
    memory = Memory.new
    refute memory.valid?
    %i[type_tag slug description body].each do |attr|
      assert_includes memory.errors.attribute_names, attr
    end
  end

  test "rejects unknown type_tag" do
    memory = Memory.new(type_tag: "nope", slug: "s", description: "d", body: "b")
    refute memory.valid?
    assert_includes memory.errors.attribute_names, :type_tag
  end

  test "accepts the four known type_tags" do
    %w[user feedback project reference].each do |type|
      memory = Memory.new(type_tag: type, slug: "slug-#{type}", description: "d", body: "b")
      assert memory.valid?, "expected #{type} to be valid: #{memory.errors.full_messages}"
    end
  end

  test "slug must be unique within a type_tag" do
    Memory.create!(type_tag: "user", slug: "role", description: "d", body: "b")
    dup = Memory.new(type_tag: "user", slug: "role", description: "d", body: "b")
    refute dup.valid?
    assert_includes dup.errors.attribute_names, :slug
  end

  test "slug can repeat across different type_tags" do
    Memory.create!(type_tag: "user", slug: "role", description: "d", body: "b")
    other = Memory.new(type_tag: "project", slug: "role", description: "d", body: "b")
    assert other.valid?
  end

  test "slug length is capped at 64" do
    memory = Memory.new(type_tag: "user", slug: "x" * 65, description: "d", body: "b")
    refute memory.valid?
    assert_includes memory.errors.attribute_names, :slug
  end

  test "description length is capped at 140" do
    memory = Memory.new(type_tag: "user", slug: "s", description: "d" * 141, body: "b")
    refute memory.valid?
    assert_includes memory.errors.attribute_names, :description
  end

  test "provenance FKs are optional" do
    memory = Memory.new(type_tag: "user", slug: "s", description: "d", body: "b")
    assert memory.valid?
    assert_nil memory.created_by_chat_id
    assert_nil memory.last_updated_by_chat_id
  end
end

class MemoryProvenanceCascadeTest < ActiveSupport::TestCase
  test "chat deletion nullifies created_by_chat_id" do
    chat = Chat.create!(version: "v3")
    memory = Memory.create!(type_tag: "user", slug: "s", description: "d", body: "b",
                            created_by_chat: chat, last_updated_by_chat: chat)
    chat.destroy
    memory.reload
    assert_nil memory.created_by_chat_id
    assert_nil memory.last_updated_by_chat_id
  end

  test "message deletion nullifies created_by_message_id" do
    chat    = Chat.create!(version: "v3")
    message = chat.messages.create!(role: "user", content: "hi")
    memory  = Memory.create!(type_tag: "user", slug: "s", description: "d", body: "b",
                             created_by_message: message, last_updated_by_message: message)
    message.destroy
    memory.reload
    assert_nil memory.created_by_message_id
    assert_nil memory.last_updated_by_message_id
  end
end
