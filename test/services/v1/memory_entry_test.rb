require "test_helper"

class V1::MemoryEntryTest < ActiveSupport::TestCase
  test "exposes slug, description, body, saved_at, updated_at" do
    entry = V1::MemoryEntry.new(
      slug: "role",
      description: "Senior Ruby engineer",
      body: "Works at Codeminer42",
      saved_at: Time.utc(2026, 4, 22, 14, 53),
      updated_at: nil
    )
    assert_equal "role", entry.slug
    assert_equal "Senior Ruby engineer", entry.description
    assert_equal "Works at Codeminer42", entry.body
    assert_equal Time.utc(2026, 4, 22, 14, 53), entry.saved_at
    assert_nil entry.updated_at
  end

  test "equality by slug and body content" do
    a = V1::MemoryEntry.new(slug: "x", description: "d", body: "b", saved_at: Time.utc(2026, 1, 1))
    b = V1::MemoryEntry.new(slug: "x", description: "d", body: "b", saved_at: Time.utc(2026, 1, 1))
    assert_equal a, b
  end
end
