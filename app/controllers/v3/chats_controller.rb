module V3
  class ChatsController < ApplicationController
    before_action :set_chat, only: %i[show destroy]

    def index
      @chats = Chat.where(version: "v3").order(updated_at: :desc)
    end

    def show
      @chats    = Chat.where(version: "v3").order(updated_at: :desc)
      @messages = @chat.messages.order(:created_at)
      @events   = @chat.consolidation_events.order(:created_at)
      @timeline = (@messages + @events).sort_by(&:created_at)
      @memories = V3::MemoryStore.new.load_all
    end

    def create
      chat = Chat.create!(version: "v3")
      redirect_to v3_chat_path(chat)
    end

    def destroy
      @chat.destroy
      redirect_to v3_chats_path
    end

    private

    def set_chat
      @chat = Chat.where(version: "v3").find(params[:id])
    rescue ActiveRecord::RecordNotFound
      head :not_found
    end
  end
end
