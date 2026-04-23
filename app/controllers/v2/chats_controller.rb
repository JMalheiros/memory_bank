module V2
  class ChatsController < ApplicationController
    before_action :set_chat, only: %i[show destroy]

    def index
      @chats = Chat.where(version: "v2").order(updated_at: :desc)
    end

    def show
      @chats    = Chat.where(version: "v2").order(updated_at: :desc)
      @messages = @chat.messages.order(:created_at)
      @events   = @chat.consolidation_events.order(:created_at)
      @timeline = (@messages.to_a + @events.to_a).sort_by(&:created_at)
      @memories = V1::MemoryStore.new.load_all
    end

    def create
      chat = V2::ChatAgent.create!(version: "v2")
      redirect_to v2_chat_path(chat)
    end

    def destroy
      @chat.destroy
      redirect_to v2_chats_path
    end

    private

    def set_chat
      @chat = Chat.where(version: "v2").find(params[:id])
    end
  end
end
