require "test_helper"

class ChatTest < ActiveSupport::TestCase
  test "new chat defaults version to v1" do
    chat = Chat.new
    assert_equal "v1", chat.version
  end

  test "title is nullable" do
    chat = Chat.new
    assert_nil chat.title
    chat.title = "Hello"
    assert_equal "Hello", chat.title
  end

  test "version is indexed" do
    indexes = ActiveRecord::Base.connection.indexes(:chats)
    assert indexes.any? { |i| i.columns == ["version"] }, "expected index on chats.version"
  end
end
