require "test_helper"

class V3::Tools::SaveMemoryTest < ActiveSupport::TestCase
  setup do
    @chat    = Chat.create!(version: "v3")
    @message = @chat.messages.create!(role: "user", content: "hi")
  end

  def provenance
    @prov ||= -> { {chat_id: @chat.id, message_id: @message.id} }
  end

  test "creates a new entry, stamps provenance, returns created: true" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "b"
    )
    assert_equal({ok: true, type: "user", slug: "role", created: true}, result)

    memory = Memory.find_by(type_tag: "user", slug: "role")
    assert_equal @chat.id,    memory.created_by_chat_id
    assert_equal @message.id, memory.created_by_message_id
  end

  test "rejects unknown type" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "nope", slug: "s", description: "d", body: "b"
    )
    refute result[:ok]
    assert_match(/unknown type/i, result[:error])
  end

  test "rejects slug longer than 64 chars" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "x" * 65, description: "d", body: "b"
    )
    refute result[:ok]
  end

  test "rejects body longer than 500 chars" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "x" * 501
    )
    refute result[:ok]
    assert_match(/body too long/i, result[:error])
  end

  test "accepts body exactly 500 chars" do
    result = V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "x" * 500
    )
    assert result[:ok]
  end

  test "collapses runs of blank lines" do
    V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "first\n\n\n\nsecond"
    )
    stored = Memory.find_by!(type_tag: "user", slug: "role").body
    assert_includes stored, "first\n\nsecond"
    refute_match(/\n\n\n/, stored)
  end

  test "strips trailing whitespace from each line" do
    V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "a   \nb   "
    )
    stored = Memory.find_by!(type_tag: "user", slug: "role").body
    refute_match(/ +\n/, stored)
  end

  test "returns skipped: true on >= 80% Jaccard similarity without bumping last_updated_*" do
    tool = V3::Tools::SaveMemory.new(provenance: provenance)
    tool.execute(type: "user", slug: "role", description: "d",
                 body: "one two three four five six seven eight nine ten")

    memory = Memory.find_by!(type_tag: "user", slug: "role")
    original_updated = memory.last_updated_by_message_id

    other_chat    = Chat.create!(version: "v3")
    other_message = other_chat.messages.create!(role: "user", content: "again")
    other_tool = V3::Tools::SaveMemory.new(provenance: -> {
      {chat_id: other_chat.id, message_id: other_message.id}
    })

    result = other_tool.execute(type: "user", slug: "role", description: "d",
                                body: "one two three four five six seven eight nine")
    assert result[:skipped], "expected skipped, got #{result.inspect}"

    memory.reload
    assert_equal original_updated, memory.last_updated_by_message_id,
                 "similarity short-circuit must not bump last_updated_*"
  end

  test "replace bumps last_updated_* provenance only" do
    V3::Tools::SaveMemory.new(provenance: provenance).execute(
      type: "user", slug: "role", description: "d", body: "first body content"
    )

    other_chat    = Chat.create!(version: "v3")
    other_message = other_chat.messages.create!(role: "user", content: "later")
    V3::Tools::SaveMemory.new(provenance: -> {
      {chat_id: other_chat.id, message_id: other_message.id}
    }).execute(type: "user", slug: "role", description: "d",
               body: "completely different payload without overlap")

    memory = Memory.find_by!(type_tag: "user", slug: "role")
    assert_equal @chat.id,          memory.created_by_chat_id
    assert_equal @message.id,       memory.created_by_message_id
    assert_equal other_chat.id,     memory.last_updated_by_chat_id
    assert_equal other_message.id,  memory.last_updated_by_message_id
  end

  test "nil provenance creates a row with null FKs (manual create)" do
    result = V3::Tools::SaveMemory.new(provenance: nil).execute(
      type: "user", slug: "role", description: "d", body: "b"
    )
    assert result[:ok]
    memory = Memory.find_by!(type_tag: "user", slug: "role")
    assert_nil memory.created_by_chat_id
    assert_nil memory.last_updated_by_chat_id
  end
end
