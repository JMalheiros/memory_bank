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

  test "v2 chats index routes" do
    assert_routing "/v2/chats", controller: "v2/chats", action: "index"
  end

  test "v2 messages nested under chats" do
    assert_routing(
      { method: "post", path: "/v2/chats/1/messages" },
      controller: "v2/messages", action: "create", chat_id: "1"
    )
  end

  test "v2 memory update route requires known type" do
    assert_routing(
      { method: "patch", path: "/v2/memories/user/role" },
      controller: "v2/memories", action: "update", type: "user", slug: "role"
    )
    assert_raises(ActionController::RoutingError) do
      Rails.application.routes.recognize_path("/v2/memories/bogus/x", method: :patch)
    end
  end

  test "root still redirects to /v1/chats (V2 is opt-in)" do
    get "/"
    assert_redirected_to "/v1/chats"
  end

  test "V3 chats and memories routes resolve" do
    assert_routing "/v3/chats",                  controller: "v3/chats",    action: "index"
    assert_routing({method: :post, path: "/v3/chats"}, controller: "v3/chats", action: "create")
    assert_routing({method: :post, path: "/v3/chats/1/messages"}, controller: "v3/messages", action: "create", chat_id: "1")
    assert_routing "/v3/memories",                               controller: "v3/memories", action: "index"
    assert_routing({method: :patch, path: "/v3/memories/user/role"}, controller: "v3/memories", action: "update", type: "user", slug: "role")
    assert_routing({method: :delete, path: "/v3/memories/user/role"}, controller: "v3/memories", action: "destroy", type: "user", slug: "role")
  end
end
