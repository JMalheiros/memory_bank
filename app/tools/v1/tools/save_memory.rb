module V1
  module Tools
    class SaveMemory < RubyLLM::Tool
      description <<~DESC
        Save a memory so it persists across future chats. Use when the user
        reveals a durable fact (who they are, what they prefer, an ongoing
        project, or a reference to an external resource). Pick the most
        specific type. Choose a short stable slug; reusing a slug updates
        the existing entry.
      DESC

      param :type,        type: :string, desc: "One of: user, feedback, project, reference"
      param :slug,        type: :string, desc: "Short stable id within the type, 1-64 chars"
      param :description, type: :string, desc: "One-line hook for future retrieval (<= 140 chars)"
      param :body,        type: :string, desc: "The full memory content, Markdown allowed"

      def execute(type:, slug:, description:, body:)
        type_sym = type.to_s.to_sym
        return err("unknown type: #{type.inspect}") unless V1::MemoryStore::TYPES.include?(type_sym)
        return err("slug must be 1-64 chars")       unless slug.is_a?(String) && (1..64).cover?(slug.length)
        return err("description required")          if description.to_s.strip.empty?
        return err("body required")                 if body.to_s.strip.empty?

        store   = V1::MemoryStore.new
        existed = !store.find(type_sym, slug).nil?
        store.upsert(type_sym, slug, description: description, body: body)

        {ok: true, type: type, slug: slug, created: !existed}
      rescue => e
        Rails.logger.error("[V1::Tools::SaveMemory] #{e.class}: #{e.message}")
        err("internal_error: #{e.message}")
      end

      private

      def err(message) = {ok: false, error: message}
    end
  end
end
