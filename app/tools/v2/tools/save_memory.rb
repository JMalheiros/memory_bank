require "set"

module V2
  module Tools
    class SaveMemory < RubyLLM::Tool
      MAX_BODY_CHARS = 500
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

      def execute(type:, slug:, description:, body:)
        type_sym = type.to_s.to_sym
        return err("unknown type: #{type.inspect}") unless V1::MemoryStore::TYPES.include?(type_sym)
        return err("slug must be 1-64 chars")       unless slug.is_a?(String) && (1..64).cover?(slug.length)
        return err("description required")          if description.to_s.strip.empty?
        return err("body required")                 if body.to_s.strip.empty?
        return err("body too long (max #{MAX_BODY_CHARS} chars); rewrite more tightly") if body.to_s.length > MAX_BODY_CHARS

        normalized_body = normalize_body(body)

        store    = V1::MemoryStore.new
        existing = store.find(type_sym, slug)

        if existing && jaccard(existing.body, normalized_body) >= SIMILARITY_THRESHOLD
          return {ok: true, type: type, slug: slug, created: false, skipped: true}
        end

        store.upsert(type_sym, slug, description: description, body: normalized_body)
        {ok: true, type: type, slug: slug, created: existing.nil?}
      rescue => e
        Rails.logger.error("[V2::Tools::SaveMemory] #{e.class}: #{e.message}")
        err("internal_error: #{e.message}")
      end

      private

      def err(message) = {ok: false, error: message}

      def normalize_body(raw)
        raw.to_s
           .gsub(/[ \t]+(?=\n)/, "")   # strip trailing spaces/tabs on each line
           .gsub(/\n{3,}/, "\n\n")     # collapse blank-line runs
           .gsub(/\A\s*\n/, "")        # trim leading blank lines
           .gsub(/\n\s*\z/, "\n")      # trim trailing blank lines (keep exactly one newline? actually rstrip)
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
