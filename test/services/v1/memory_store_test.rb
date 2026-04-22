require "test_helper"

class V1::MemoryStoreTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "knows the four types" do
    assert_equal %i[user feedback project reference], V1::MemoryStore::TYPES
  end

  test "returns absolute file path for a type" do
    with_tmp_memory_root do |root|
      store = V1::MemoryStore.new
      assert_equal root.join("user.md"), store.path_for(:user)
    end
  end

  test "path_for rejects unknown type" do
    store = V1::MemoryStore.new
    assert_raises(ArgumentError) { store.path_for(:nope) }
  end

  test "list returns [] when file does not exist" do
    with_tmp_memory_root do
      assert_equal [], V1::MemoryStore.new.list(:user)
    end
  end
end
