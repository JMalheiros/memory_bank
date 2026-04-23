require "test_helper"

class V2::Tools::DeleteMemoryTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "removes an existing entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "d", body: "b")
      result = V2::Tools::DeleteMemory.new.execute(type: "user", slug: "role")
      assert_equal({ok: true, type: "user", slug: "role"}, result)
      assert_nil V1::MemoryStore.new.find(:user, "role")
    end
  end

  test "returns not_found for missing slug" do
    with_tmp_memory_root do
      result = V2::Tools::DeleteMemory.new.execute(type: "user", slug: "ghost")
      refute result[:ok]
      assert_equal "not_found", result[:error]
    end
  end

  test "rejects unknown type" do
    with_tmp_memory_root do
      result = V2::Tools::DeleteMemory.new.execute(type: "nope", slug: "x")
      refute result[:ok]
      assert_match(/unknown type/i, result[:error])
    end
  end
end
