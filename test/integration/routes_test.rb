require "test_helper"

class RoutesTest < ActionDispatch::IntegrationTest
  test "root redirects to /v1/chats" do
    get "/"
    assert_redirected_to "/v1/chats"
  end

  test "v1 chats index routes" do
    assert_routing "/v1/chats", controller: "v1/chats", action: "index"
  end

  test "v1 memory update route requires known type" do
    assert_routing(
      { method: "patch", path: "/v1/memories/user/role" },
      controller: "v1/memories", action: "update", type: "user", slug: "role"
    )
    assert_raises(ActionController::RoutingError) do
      Rails.application.routes.recognize_path("/v1/memories/bogus/x", method: :patch)
    end
  end
end
