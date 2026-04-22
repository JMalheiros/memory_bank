module V1
  class MemoriesController < ApplicationController
    before_action :resolve_type, only: %i[update destroy create]

    def index
      @memories = V1::MemoryStore.new.load_all
    end

    def create
      result = V1::Tools::SaveMemory.new.execute(
        type: params.require(:type),
        slug: params.require(:slug),
        description: params.require(:description),
        body: params.require(:body)
      )
      if result[:ok]
        @memories = V1::MemoryStore.new.load_all
        respond_to do |format|
          format.turbo_stream
          format.html { redirect_to v1_memories_path }
        end
      else
        render plain: result[:error], status: :unprocessable_entity
      end
    end

    def update
      store = V1::MemoryStore.new
      existing = store.find(@type, params[:slug])
      return head :not_found unless existing

      store.upsert(@type, params[:slug],
                   description: params.require(:description),
                   body: params.require(:body))
      @memories = store.load_all
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v1_memories_path }
      end
    end

    def destroy
      store = V1::MemoryStore.new
      return head :not_found unless store.delete(@type, params[:slug])
      @memories = store.load_all
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v1_memories_path }
      end
    end

    private

    def resolve_type
      type = (params[:type] || params.dig(:memory, :type)).to_s.to_sym
      head :bad_request and return unless V1::MemoryStore::TYPES.include?(type)
      @type = type
    end
  end
end
