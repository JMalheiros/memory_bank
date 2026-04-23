require "test_helper"

class V3::MemoriesHelperTest < ActionView::TestCase
  include V3::MemoriesHelper

  setup do
    @chat_a = Chat.create!(version: "v3", title: "Chat A")
    @chat_b = Chat.create!(version: "v3", title: "Chat B")
  end

  def memory(**overrides)
    Memory.create!({type_tag: "user", slug: SecureRandom.hex(4), description: "d", body: "b"}.merge(overrides))
  end

  test "Created manually when both FK columns are null" do
    m = memory
    assert_match(/Created manually/i, memory_provenance_label(m))
  end

  test "Created in <A> when only created_by_chat is set and last_updated same chat" do
    m = memory(created_by_chat: @chat_a, last_updated_by_chat: @chat_a)
    label = memory_provenance_label(m)
    assert_match(/Created in/, label)
    assert_match "Chat A", label
    refute_match(/Updated in/, label)
  end

  test "Created in <A> · Updated in <B> when both FK columns point at different live chats" do
    m = memory(created_by_chat: @chat_a, last_updated_by_chat: @chat_b)
    label = memory_provenance_label(m)
    assert_match "Chat A", label
    assert_match "Chat B", label
    assert_match(/Updated in/, label)
  end

  test "Created in <A> · Updated manually when last_updated_by_chat is null after a chat created it" do
    m = memory(created_by_chat: @chat_a, last_updated_by_chat: nil)
    label = memory_provenance_label(m)
    assert_match "Chat A", label
    assert_match(/Updated manually/, label)
  end

  test "Created manually · Updated in <B> when created_by_chat is null but last_updated_by_chat is set" do
    m = memory(created_by_chat: nil, last_updated_by_chat: @chat_b)
    label = memory_provenance_label(m)
    assert_match(/Created manually/, label)
    assert_match "Chat B", label
  end

  test "Source chat deleted when FK is non-null but association is nil" do
    # Simulate an inconsistency: FK populated, but the chat record is gone.
    # `dependent: :nullify` on Chat nulls the FK on a normal destroy, so we
    # can't reproduce this via Chat#destroy — construct an unpersisted Memory
    # with a dangling FK id instead.
    m = Memory.new(type_tag: "user", slug: "x", description: "d", body: "b",
                   created_by_chat_id: 99_999)
    assert_nil m.created_by_chat
    assert_match(/Source chat deleted/, memory_provenance_label(m))
  end
end
