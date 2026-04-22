RubyLLM.configure do |config|
  api_key = Rails.application.credentials.dig(:gemini, :api_key)
  if api_key.blank?
    Rails.logger.warn(
      "[ruby_llm] Gemini API key not configured. " \
      "V1 chat will fail until you run `bin/rails credentials:edit` " \
      "and add gemini.api_key."
    )
  end
  config.gemini_api_key = api_key
  config.default_model  = "gemini-2.5-flash"
  config.use_new_acts_as = true
end
