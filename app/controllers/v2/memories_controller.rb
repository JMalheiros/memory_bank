module V2
  class MemoriesController < ApplicationController
    before_action :resolve_type, only: %i[update destroy create]

    def index
      @memories = V1::MemoryStore.new.load_all
    end

    def create
      result = V2::Tools::SaveMemory.new.execute(
        type: params.require(:type),
        slug: params.require(:slug),
        description: params.require(:description),
        body: params.require(:body)
      )
      if result[:ok]
        @memories = V1::MemoryStore.new.load_all
        respond_to do |format|
          format.turbo_stream
          format.html { redirect_to v2_memories_path }
        end
      else
        render plain: result[:error], status: :unprocessable_entity
      end
    end

    def update
      result = V2::Tools::SaveMemory.new.execute(
        type: @type.to_s, slug: params[:slug],
        description: params.require(:description),
        body: params.require(:body)
      )
      if result[:ok]
        @memories = V1::MemoryStore.new.load_all
        respond_to do |format|
          format.turbo_stream
          format.html { redirect_to v2_memories_path }
        end
      else
        render plain: result[:error], status: :unprocessable_entity
      end
    end

    def destroy
      result = V2::Tools::DeleteMemory.new.execute(type: @type.to_s, slug: params[:slug])
      return head :not_found if !result[:ok] && result[:error] == "not_found"
      @memories = V1::MemoryStore.new.load_all
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to v2_memories_path }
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
