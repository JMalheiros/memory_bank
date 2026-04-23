module V3
  class MemoriesController < ApplicationController
    before_action :resolve_type, only: %i[update destroy create]

    def index
      @memories = V3::MemoryStore.new.load_all
    end

    def create
      store = V3::MemoryStore.new
      type  = params.require(:type)
      store.upsert(
        type,
        params.require(:slug),
        description: params.require(:description),
        body:        params.require(:body),
        provenance:  nil
      )
      @memories = store.load_all

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v3_memories_path }
      end
    end

    def update
      store = V3::MemoryStore.new
      memory = store.find(@type, params[:slug])
      return head :not_found unless memory

      memory.update!(
        description: params.require(:description),
        body:        params.require(:body),
        last_updated_by_chat_id:    nil,
        last_updated_by_message_id: nil
      )
      @memories = store.load_all

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v3_memories_path }
      end
    end

    def destroy
      store = V3::MemoryStore.new
      return head :not_found unless store.delete(@type, params[:slug])
      @memories = store.load_all

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v3_memories_path }
      end
    end

    private

    def resolve_type
      type = (params[:type] || params.dig(:memory, :type)).to_s
      head :bad_request and return unless Memory::TYPES.include?(type)
      @type = type
    end
  end
end
