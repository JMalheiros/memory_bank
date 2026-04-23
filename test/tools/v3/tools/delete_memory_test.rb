require "test_helper"

class V3::Tools::DeleteMemoryTest < ActiveSupport::TestCase
  test "returns ok: true and removes the row when present" do
    Memory.create!(type_tag: "user", slug: "role", description: "d", body: "b")

    result = V3::Tools::DeleteMemory.new.execute(type: "user", slug: "role")

    assert_equal({ok: true, type: "user", slug: "role"}, result)
    assert_nil Memory.find_by(type_tag: "user", slug: "role")
  end

  test "returns not_found when slug is missing" do
    result = V3::Tools::DeleteMemory.new.execute(type: "user", slug: "missing")
    assert_equal({ok: false, error: "not_found"}, result)
  end

  test "rejects unknown type" do
    result = V3::Tools::DeleteMemory.new.execute(type: "nope", slug: "s")
    refute result[:ok]
    assert_match(/unknown type/i, result[:error])
  end
end
