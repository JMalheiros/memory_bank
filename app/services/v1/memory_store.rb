require "set"

module V1
  class MemoryStore
    TYPES = %i[user feedback project reference].freeze

    HEADERS = {
      user:      "# User memories\n\nWho the user is — role, goals, skills, responsibilities.\n",
      feedback:  "# Feedback memories\n\nHow the user wants to collaborate.\n",
      project:   "# Project memories\n\nOngoing work, initiatives, deadlines, people.\n",
      reference: "# Reference memories\n\nPointers to external systems and docs.\n"
    }.freeze

    def initialize(root: Rails.configuration.x.memory_bank.v1_root)
      @root = Pathname.new(root)
    end

    def path_for(type)
      raise ArgumentError, "unknown type: #{type.inspect}" unless TYPES.include?(type)
      @root.join("#{type}.md")
    end

    def list(type)
      path = path_for(type)
      return [] unless path.exist?
      parse(path.read)
    end

    def find(type, slug)
      list(type).find { |e| e.slug == slug }
    end

    def upsert(type, slug, description:, body:)
      entries = list(type)
      now     = Time.current.utc
      index   = entries.index { |e| e.slug == slug }

      if index
        existing = entries[index]
        entries[index] = MemoryEntry.new(
          slug: slug,
          description: description,
          body: body,
          saved_at: existing.saved_at,
          updated_at: now
        )
      else
        entries << MemoryEntry.new(
          slug: slug,
          description: description,
          body: body,
          saved_at: now,
          updated_at: nil
        )
      end

      write(type, entries)
      entries.find { |e| e.slug == slug }
    end

    def delete(type, slug)
      entries = list(type)
      before  = entries.size
      entries = entries.reject { |e| e.slug == slug }
      return false if entries.size == before
      write(type, entries)
      true
    end

    def load_all
      TYPES.to_h { |t| [t, list(t)] }
    end

    def render_for_prompt
      lines = []
      load_all.each do |type, entries|
        lines << "## #{type}"
        if entries.empty?
          lines << "_(none)_"
        else
          entries.each do |e|
            lines << "### #{e.slug}"
            lines << "_#{e.description}_"
            lines << ""
            lines << e.body.strip
            lines << ""
          end
        end
        lines << ""
      end
      lines.join("\n").rstrip + "\n"
    end

    private

    def write(type, entries)
      path = path_for(type)
      FileUtils.mkdir_p(path.dirname)
      content = HEADERS.fetch(type).dup + "\n" + entries.map { |e| render(e) }.join("\n")
      File.atomic_write(path.to_s) { |f| f.write(content) }
    end

    def render(entry)
      lines = ["## #{entry.slug}", "",
               "- **Description:** #{entry.description}",
               "- **Saved:** #{entry.saved_at.utc.iso8601}"]
      lines << "- **Updated:** #{entry.updated_at.utc.iso8601}" if entry.updated_at
      lines << "" << entry.body.strip << ""
      lines.join("\n")
    end

    ENTRY_REGEX = /\A\s*-\s+\*\*Description:\*\*\s*(?<desc>.+?)\s*$\s*-\s+\*\*Saved:\*\*\s*(?<saved>\S+)\s*$(?:\s*-\s+\*\*Updated:\*\*\s*(?<updated>\S+)\s*$)?/m

    def parse(raw)
      # Split on lines that begin with "## " (the section headers). The body
      # preceding the first "## " is the file header and is discarded.
      chunks = raw.split(/^##\s+/m)
      return [] if chunks.length <= 1

      entries = []
      seen = Set.new

      chunks[1..].each do |chunk|
        slug, rest = chunk.split("\n", 2)
        slug = slug.to_s.strip
        next if slug.empty?

        if seen.include?(slug)
          Rails.logger.warn("[V1::MemoryStore] duplicate slug #{slug.inspect}; keeping first")
          next
        end

        match = ENTRY_REGEX.match(rest.to_s)
        unless match
          Rails.logger.warn("[V1::MemoryStore] malformed entry for slug #{slug.inspect}; skipping")
          next
        end

        body = rest.to_s.sub(ENTRY_REGEX, "").strip
        entries << MemoryEntry.new(
          slug: slug,
          description: match[:desc],
          body: body,
          saved_at: Time.iso8601(match[:saved]),
          updated_at: match[:updated] && Time.iso8601(match[:updated])
        )
        seen << slug
      end

      entries
    end
  end
end
