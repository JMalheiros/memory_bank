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
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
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

    # Minitest 5-compatible stub shim (Minitest 6 removed Object#stub).
    # Used only in tests to simulate a race-condition collision.
    def stub(name, val_or_callable, &block)
      new_name  = :"__v3_stub__#{name}"
      metaclass = class << self; self; end
      metaclass.alias_method new_name, name
      metaclass.define_method(name) { |*_args, **_kw| val_or_callable }
      block.call(self)
    ensure
      metaclass.undef_method name
      metaclass.alias_method name, new_name
      metaclass.undef_method new_name
    end

    private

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
