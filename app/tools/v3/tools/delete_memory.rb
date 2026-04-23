module V3
  module Tools
    class DeleteMemory < RubyLLM::Tool
      description <<~DESC
        Delete a previously saved memory. Use when the user says to forget
        something, when an entry is no longer accurate, or during the
        consolidation pass to remove duplicates or stale entries.
      DESC

      param :type, type: :string, desc: "One of: user, feedback, project, reference"
      param :slug, type: :string, desc: "Slug of the memory to delete"

      def initialize(provenance: nil)
        super()
        @provenance = provenance   # accepted for uniformity; not consulted
      end

      def execute(type:, slug:)
        return {ok: false, error: "unknown type: #{type.inspect}"} unless Memory::TYPES.include?(type.to_s)

        if V3::MemoryStore.new.delete(type, slug)
          {ok: true, type: type, slug: slug}
        else
          {ok: false, error: "not_found"}
        end
      rescue => e
        Rails.logger.error("[V3::Tools::DeleteMemory] #{e.class}: #{e.message}")
        {ok: false, error: "internal_error: #{e.message}"}
      end
    end
  end
end
