module V4
  module Tools
    class LoadMemory < RubyLLM::Tool
      description <<~DESC
        Load the full body of a memory by its type and slug. Use when the
        index shows a memory that might be relevant to the current user turn
        and you need to read its contents before answering. Do not answer
        from the description line alone — descriptions are summaries, not
        sources. Returns {ok: true, body: "..."} on success, or
        {ok: false, error: "not_found"} if no memory with that type/slug
        exists.
      DESC

      param :type, type: :string, desc: "One of: user, feedback, project, reference"
      param :slug, type: :string, desc: "Memory slug within the type"

      def execute(type:, slug:)
        unless Memory::TYPES.include?(type.to_s)
          return {
            ok: false,
            error: "invalid type; must be one of: #{Memory::TYPES.join(', ')}"
          }
        end

        memory = Memory.find_by(type_tag: type.to_s, slug: slug.to_s)
        return {ok: false, error: "not_found"} unless memory

        {ok: true, body: memory.body}
      rescue => e
        Rails.logger.error("[V4::Tools::LoadMemory] #{e.class}: #{e.message}")
        {ok: false, error: "internal_error: #{e.message}"}
      end
    end
  end
end
