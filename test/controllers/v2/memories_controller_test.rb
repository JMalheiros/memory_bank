require "test_helper"

class V2::MemoriesControllerTest < ActionDispatch::IntegrationTest
  include MemoryStoreHelper

  test "index renders all memories" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "r", body: "b")
      get "/v2/memories"
      assert_response :success
      assert_match "role", response.body
    end
  end

  test "create upserts a new entry through V2 tool (with body cap)" do
    with_tmp_memory_root do
      post "/v2/memories",
           params: { type: "user", slug: "role", description: "d", body: "b" },
           as: :turbo_stream
      assert_response :success
      assert_equal "role", V1::MemoryStore.new.find(:user, "role").slug
    end
  end

  test "create rejects body over 500 chars" do
    with_tmp_memory_root do
      post "/v2/memories",
           params: { type: "user", slug: "role", description: "d", body: "x" * 501 },
           as: :turbo_stream
      assert_response :unprocessable_entity
    end
  end

  test "update modifies an entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "old", body: "old")
      patch "/v2/memories/user/role",
            params: { description: "new", body: "new body" },
            as: :turbo_stream
      assert_response :success
      assert_equal "new body", V1::MemoryStore.new.find(:user, "role").body.strip
    end
  end

  test "destroy removes an entry" do
    with_tmp_memory_root do
      V1::MemoryStore.new.upsert(:user, "role", description: "d", body: "b")
      delete "/v2/memories/user/role", as: :turbo_stream
      assert_response :success
      assert_nil V1::MemoryStore.new.find(:user, "role")
    end
  end

  test "destroy returns 404 for unknown slug" do
    with_tmp_memory_root do
      delete "/v2/memories/user/ghost", as: :turbo_stream
      assert_response :not_found
    end
  end
end
