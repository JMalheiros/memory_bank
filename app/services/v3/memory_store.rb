require "set"

module V3
  class MemoryStore
    def list(type)
      Memory.where(type_tag: type.to_s).order(:slug)
    end

    def find(type, slug)
      Memory.find_by(type_tag: type.to_s, slug: slug)
    end

    def upsert(type, slug, description:, body:, provenance:)
      memory  = fetch_or_build(type, slug)
      created = memory.new_record?

      memory.description = description
      memory.body        = body

      stamp_provenance(memory, provenance, created: created)

      begin
        memory.save!
      rescue ActiveRecord::RecordNotUnique => e
        memory = Memory.find_by!(type_tag: type.to_s, slug: slug)
        memory.update!(description: description, body: body)
        stamp_provenance(memory, provenance, created: false)
        memory.save!
        created = false
      end

      {memory: memory, created: created}
    end

    def delete(type, slug)
      memory = find(type, slug)
      return false unless memory
      memory.destroy
      true
    end

    def load_all
      Memory::TYPES.to_h { |t| [t.to_sym, list(t).to_a] }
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
            lines << e.body.to_s.strip
            lines << ""
          end
        end
        lines << ""
      end
      lines.join("\n").rstrip + "\n"
    end

    def render_index_for_prompt(exclude_ids: [])
      exclude_set = Array(exclude_ids).to_set
      lines = []
      Memory::TYPES.each do |type|
        lines << "## #{type}"
        entries = list(type).reject { |m| exclude_set.include?(m.id) }
        if entries.empty?
          lines << "_(none)_"
        else
          entries.each do |m|
            lines << "- #{m.slug} — #{m.description} (updated #{format_recency(m.updated_at)})"
          end
        end
        lines << ""
      end
      lines.join("\n").rstrip + "\n"
    end

    def render_subset_for_prompt(subset)
      grouped = Array(subset).group_by { |m| m.type_tag }

      lines = []
      Memory::TYPES.each do |type|
        entries = (grouped[type] || []).sort_by(&:slug)
        next if entries.empty?

        lines << "## #{type}"
        entries.each do |e|
          lines << "### #{e.slug}"
          lines << "_#{e.description}_"
          lines << ""
          lines << e.body.to_s.strip
          lines << ""
        end
        lines << ""
      end
      lines.join("\n").rstrip + "\n"
    end

    private

    def format_recency(timestamp)
      seconds = (Time.current - timestamp).to_i
      return "just now" if seconds < 60

      minutes = seconds / 60
      return "#{minutes}m ago" if minutes < 60

      hours = minutes / 60
      return "#{hours}h ago" if hours < 24

      days = hours / 24
      "#{days}d ago"
    end

    def fetch_or_build(type, slug)
      Memory.find_or_initialize_by(type_tag: type.to_s, slug: slug)
    end

    def stamp_provenance(memory, provenance, created:)
      return if provenance.nil?
      chat_id    = provenance[:chat_id]
      message_id = provenance[:message_id]

      if created
        memory.created_by_chat_id         = chat_id
        memory.created_by_message_id      = message_id
      end
      memory.last_updated_by_chat_id    = chat_id
      memory.last_updated_by_message_id = message_id
    end
  end
end
