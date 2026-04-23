require "test_helper"

class V2::Tools::SaveMemoryTest < ActiveSupport::TestCase
  include MemoryStoreHelper

  test "creates a new entry and returns {ok: true, created: true}" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "Senior Ruby engineer", body: "Works at CM42."
      )
      assert_equal({ok: true, type: "user", slug: "role", created: true}, result)
    end
  end

  test "rejects body longer than 500 chars" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "x" * 501
      )
      refute result[:ok]
      assert_match(/body too long/i, result[:error])
    end
  end

  test "accepts body exactly 500 chars" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "x" * 500
      )
      assert result[:ok]
    end
  end

  test "rejects unknown type (inherited from V1 shape)" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "nope", slug: "x", description: "d", body: "b"
      )
      refute result[:ok]
      assert_match(/unknown type/i, result[:error])
    end
  end
end
