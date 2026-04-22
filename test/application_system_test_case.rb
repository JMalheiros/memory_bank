require "test_helper"

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  # rack_test avoids Selenium/Chrome dependencies. Turbo Stream responses
  # still render; no JS is asserted in V1.
  driven_by :rack_test
end
