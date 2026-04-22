module V1
  class ChatsController < ApplicationController
    before_action :set_chat, only: %i[show destroy]

    def index
      @chats = Chat.where(version: "v1").order(updated_at: :desc)
    end

    def show
      @chats    = Chat.where(version: "v1").order(updated_at: :desc)
      @messages = @chat.messages.order(:created_at)
      @memories = V1::MemoryStore.new.load_all
    end

    def create
      chat = V1::ChatAgent.create!(version: "v1")
      redirect_to v1_chat_path(chat)
    end

    def destroy
      @chat.destroy
      redirect_to v1_chats_path
    end

    private

    def set_chat
      @chat = Chat.where(version: "v1").find(params[:id])
    end
  end
end
