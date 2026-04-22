module V1
  class MemoryEntry < Data.define(:slug, :description, :body, :saved_at, :updated_at)
    def self.new(slug:, description:, body:, saved_at:, updated_at: nil)
      super(slug: slug, description: description, body: body,
            saved_at: saved_at, updated_at: updated_at)
    end
  end
end
