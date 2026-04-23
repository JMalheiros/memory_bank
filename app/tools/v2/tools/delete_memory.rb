module V2
  module Tools
    class DeleteMemory < RubyLLM::Tool
      description <<~DESC
        Delete a previously saved memory. Use when the user says to forget
        something, when an entry is no longer accurate, or during the
        consolidation pass to remove duplicates or stale entries.
      DESC

      param :type, type: :string, desc: "One of: user, feedback, project, reference"
      param :slug, type: :string, desc: "Slug of the memory to delete"

      def execute(type:, slug:)
        type_sym = type.to_s.to_sym
        return {ok: false, error: "unknown type: #{type.inspect}"} unless V1::MemoryStore::TYPES.include?(type_sym)

        if V1::MemoryStore.new.delete(type_sym, slug)
          {ok: true, type: type, slug: slug}
        else
          {ok: false, error: "not_found"}
        end
      rescue => e
        Rails.logger.error("[V2::Tools::DeleteMemory] #{e.class}: #{e.message}")
        {ok: false, error: "internal_error: #{e.message}"}
      end
    end
  end
end
