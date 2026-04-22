ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"
require "mocha/minitest"

# Tests never hit the real Gemini API (see RubyLLMStub), but provider
# initialisation still checks the key is present when a Chat is saved.
RubyLLM.config.gemini_api_key = "test-gemini-key" if RubyLLM.config.gemini_api_key.blank?

Dir[Rails.root.join("test/support/**/*.rb")].each { |f| require f }

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # The initializer test nils gemini_api_key to assert the warning path.
    # Guarantee every other test sees a non-blank placeholder so Chat.create!
    # can resolve the Gemini provider.
    setup do
      RubyLLM.config.gemini_api_key = "test-gemini-key" if RubyLLM.config.gemini_api_key.blank?
    end
  end
end
