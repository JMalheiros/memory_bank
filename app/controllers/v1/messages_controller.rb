module V1
  class MessagesController < ApplicationController
    def create
      @chat = Chat.where(version: "v1").find(params[:chat_id])
      content = params.require(:content)

      assign_title_if_blank(content)

      V1::ChatAgent.find(@chat.id).ask(content)

      ordered = @chat.messages.order(:created_at)
      @assistant_message = ordered.where(role: "assistant").last
      @user_message      = ordered.where(role: "user").last
      @memories          = V1::MemoryStore.new.load_all

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v1_chat_path(@chat) }
      end
    rescue RubyLLM::Error => e
      @error = e.message
      render :error, status: :service_unavailable, formats: [:turbo_stream]
    end

    private

    def assign_title_if_blank(content)
      return if @chat.title.present?
      @chat.update!(title: content.to_s.split.first(10).join(" ").truncate(60))
    end
  end
end
