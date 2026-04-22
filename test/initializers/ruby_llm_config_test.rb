require "test_helper"

class RubyLLMConfigTest < ActiveSupport::TestCase
  test "configures default model to gemini 2.5 flash" do
    assert_equal "gemini-2.5-flash", RubyLLM.config.default_model
  end

  test "logs warning when gemini api key is missing" do
    Rails.application.credentials.stubs(:dig).with(:gemini, :api_key).returns(nil)
    output = capture_log { load Rails.root.join("config/initializers/ruby_llm.rb") }
    assert_match(/gemini api key not configured/i, output)
  end

  private

  def capture_log
    io = StringIO.new
    prior = Rails.logger
    Rails.logger = Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = prior
  end
end
