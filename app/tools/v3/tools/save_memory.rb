require "set"

module V3
  module Tools
    class SaveMemory < RubyLLM::Tool
      MAX_BODY_CHARS       = 500
      SIMILARITY_THRESHOLD = 0.80

      description <<~DESC
        Save a memory so it persists across future chats. Use when the user
        reveals a durable fact. A separate consolidation pass runs every 15
        user messages and will review/compress saved memory, so keep each
        save focused on one clear fact. Body must be <= 500 chars; the tool
        will reject anything longer.
      DESC

      param :type,        type: :string, desc: "One of: user, feedback, project, reference"
      param :slug,        type: :string, desc: "Short stable id within the type, 1-64 chars"
      param :description, type: :string, desc: "One-line hook for future retrieval (<= 140 chars)"
      param :body,        type: :string, desc: "Memory content, Markdown allowed, <= 500 chars"

      def initialize(provenance: nil)
        super()
        @provenance = provenance
      end

      def execute(type:, slug:, description:, body:)
        return err("unknown type: #{type.inspect}") unless Memory::TYPES.include?(type.to_s)
        return err("slug must be 1-64 chars")       unless slug.is_a?(String) && (1..64).cover?(slug.length)
        return err("description required")          if description.to_s.strip.empty?
        return err("body required")                 if body.to_s.strip.empty?
        return err("body too long (max #{MAX_BODY_CHARS} chars); rewrite more tightly") if body.to_s.length > MAX_BODY_CHARS

        normalized_body = normalize_body(body)

        store    = V3::MemoryStore.new
        existing = store.find(type, slug)

        if existing && jaccard(existing.body, normalized_body) >= SIMILARITY_THRESHOLD
          return {ok: true, type: type, slug: slug, created: false, skipped: true}
        end

        result = store.upsert(type, slug,
                              description: description,
                              body:        normalized_body,
                              provenance:  resolved_provenance)
        {ok: true, type: type, slug: slug, created: result[:created]}
      rescue => e
        Rails.logger.error("[V3::Tools::SaveMemory] #{e.class}: #{e.message}")
        err("internal_error: #{e.message}")
      end

      private

      def err(message) = {ok: false, error: message}

      def resolved_provenance
        return nil if @provenance.nil?
        @provenance.call
      end

      def normalize_body(raw)
        raw.to_s
           .gsub(/[ \t]+(?=\n)/, "")
           .gsub(/\n{3,}/, "\n\n")
           .gsub(/\A\s*\n/, "")
           .rstrip
      end

      def jaccard(a, b)
        tokens_a = tokenize(a)
        tokens_b = tokenize(b)
        return 1.0 if tokens_a.empty? && tokens_b.empty?
        return 0.0 if tokens_a.empty? || tokens_b.empty?
        (tokens_a & tokens_b).size.to_f / (tokens_a | tokens_b).size
      end

      def tokenize(str)
        str.to_s.downcase.split(/\s+/).reject(&:empty?).to_set
      end
    end
  end
end
