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

  test "collapses runs of blank lines to a single blank line" do
    with_tmp_memory_root do
      V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "first line\n\n\n\nsecond line"
      )
      stored = V1::MemoryStore.new.find(:user, "role").body
      assert_includes stored, "first line\n\nsecond line"
      refute_match(/\n\n\n/, stored)
    end
  end

  test "strips trailing whitespace from each line" do
    with_tmp_memory_root do
      V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "hello   \nworld   "
      )
      stored = V1::MemoryStore.new.find(:user, "role").body
      refute_match(/ +\n/, stored)
      refute_match(/ +\z/, stored.strip + "\n")
    end
  end

  test "trims leading and trailing blank lines" do
    with_tmp_memory_root do
      V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "\n\n  hello\n\n"
      )
      stored = V1::MemoryStore.new.find(:user, "role").body.strip
      assert_equal "hello", stored
    end
  end

  test "returns skipped: true when body is identical to stored" do
    with_tmp_memory_root do
      tool = V2::Tools::SaveMemory.new
      tool.execute(type: "user", slug: "role", description: "d", body: "hello world")
      result = tool.execute(type: "user", slug: "role", description: "d", body: "hello world")
      assert_equal({ok: true, type: "user", slug: "role", created: false, skipped: true}, result)
    end
  end

  test "returns skipped: true when body has >= 80% Jaccard similarity to stored" do
    with_tmp_memory_root do
      tool = V2::Tools::SaveMemory.new
      tool.execute(type: "user", slug: "role", description: "d", body: "one two three four five six seven eight nine ten")
      result = tool.execute(type: "user", slug: "role", description: "d", body: "one two three four five six seven eight nine")
      assert result[:skipped], "expected skipped on 90% similar body, got #{result.inspect}"
    end
  end

  test "does not skip when similarity is below 80%" do
    with_tmp_memory_root do
      tool = V2::Tools::SaveMemory.new
      tool.execute(type: "user", slug: "role", description: "d", body: "one two three four five")
      result = tool.execute(type: "user", slug: "role", description: "d", body: "six seven eight nine ten")
      refute result[:skipped]
      assert_equal false, result[:created]  # existing slug, real update
    end
  end

  test "does not skip when slug is new" do
    with_tmp_memory_root do
      result = V2::Tools::SaveMemory.new.execute(
        type: "user", slug: "role",
        description: "d", body: "hello world"
      )
      assert_equal true, result[:created]
      refute result[:skipped]
    end
  end
end
