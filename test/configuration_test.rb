require "test_helper"

class ConfigurationTest < ActiveSupport::TestCase
  test "memory bank v1 root defaults to storage/memory" do
    expected = Rails.root.join("storage/memory")
    assert_equal expected, Rails.configuration.x.memory_bank.v1_root
  end
end
