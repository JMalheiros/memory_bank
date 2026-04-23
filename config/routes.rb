Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  root to: redirect("/v1/chats")

  namespace :v1 do
    resources :chats, only: %i[index show create destroy] do
      resources :messages, only: %i[create]
    end

    get    "memories",              to: "memories#index",   as: :memories
    post   "memories",              to: "memories#create"
    patch  "memories/:type/:slug",  to: "memories#update",  as: :memory,
           constraints: { type: /user|feedback|project|reference/ }
    delete "memories/:type/:slug",  to: "memories#destroy",
           constraints: { type: /user|feedback|project|reference/ }
  end

  namespace :v2 do
    resources :chats, only: %i[index show create destroy] do
      resources :messages, only: %i[create]
    end

    get    "memories",              to: "memories#index",   as: :memories
    post   "memories",              to: "memories#create"
    patch  "memories/:type/:slug",  to: "memories#update",  as: :memory,
           constraints: { type: /user|feedback|project|reference/ }
    delete "memories/:type/:slug",  to: "memories#destroy",
           constraints: { type: /user|feedback|project|reference/ }
  end

  namespace :v3 do
    resources :chats, only: %i[index show create destroy] do
      resources :messages, only: %i[create]
    end

    get    "memories",              to: "memories#index",   as: :memories
    post   "memories",              to: "memories#create"
    patch  "memories/:type/:slug",  to: "memories#update",  as: :memory,
           constraints: { type: /user|feedback|project|reference/ }
    delete "memories/:type/:slug",  to: "memories#destroy",
           constraints: { type: /user|feedback|project|reference/ }
  end

  namespace :v4 do
    resources :chats, only: %i[index show create destroy] do
      resources :messages, only: %i[create]
    end
  end
end
