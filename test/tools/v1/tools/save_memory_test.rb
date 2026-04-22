require "test_helper"

class V1::Tools::SaveMemoryTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "creates a new entry and returns {ok: true, created: true}" do
    with_tmp_memory_root do
      result = V1::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "Senior Ruby engineer", body: "Works at CM42."
      )
      assert_equal({ok: true, type: "user", slug: "role", created: true}, result)
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
    end
  end

  test "updates when slug already exists" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "old", body: "old body")
      result = V1::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "new", body: "new body"
      )
      assert_equal({ok: true, type: "user", slug: "role", created: false}, result)
      assert_equal "new body", V1::MemoryStore.new.find(:user, "role").body.strip
    end
  end

  test "rejects unknown type" do
    with_tmp_memory_root do
      result = V1::Tools::SaveMemory.new.execute(
        type: "nope", slug: "x", description: "d", body: "b"
      )
      refute result[:ok]
      assert_match(/unknown type/i, result[:error])
    end
  end

  test "rejects slug longer than 64 chars" do
    with_tmp_memory_root do
      result = V1::Tools::SaveMemory.new.execute(
        type: "user", slug: "x" * 65, description: "d", body: "b"
      )
      refute result[:ok]
      assert_match(/slug/i, result[:error])
    end
  end

  test "rejects missing fields" do
    with_tmp_memory_root do
      result = V1::Tools::SaveMemory.new.execute(
        type: "user", slug: "role", description: "", body: "hello"
      )
      refute result[:ok]
      assert_match(/description/i, result[:error])
    end
  end
end
