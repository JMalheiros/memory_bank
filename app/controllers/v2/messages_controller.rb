module V2
  class MessagesController < ApplicationController
    CONSOLIDATION_EVERY_N_USER_MESSAGES = 15

    def create
      @chat = Chat.where(version: "v2").find(params[:chat_id])
      content = params.require(:content)

      assign_title_if_blank(content)

      V2::ChatAgent.find(@chat.id).ask(content)

      ordered            = @chat.messages.order(:created_at)
      @assistant_message = ordered.where(role: "assistant").last
      @user_message      = ordered.where(role: "user").last
      @memories          = V1::MemoryStore.new.load_all

      maybe_enqueue_consolidation

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v2_chat_path(@chat) }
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

    def maybe_enqueue_consolidation
      user_count = @chat.messages.where(role: "user").count
      return unless user_count.positive? && (user_count % CONSOLIDATION_EVERY_N_USER_MESSAGES).zero?

      V2::ConsolidateMemoriesJob.perform_later(
        chat_id: @chat.id,
        boundary_user_count: user_count
      )
    end
  end
end
