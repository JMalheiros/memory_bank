module V3::MemoriesHelper
  def memory_provenance_label(memory)
    created_label = chat_phrase(memory, fk_column: :created_by_chat_id,      association: memory.created_by_chat,      verb: "Created")
    updated_label = chat_phrase(memory, fk_column: :last_updated_by_chat_id, association: memory.last_updated_by_chat, verb: "Updated")

    return "Source chat deleted" if created_label == :source_deleted || updated_label == :source_deleted

    parts = [created_label]
    parts << updated_label unless updated_label == :skip

    parts.compact.join(" · ").html_safe
  end

  private

  def chat_phrase(memory, fk_column:, association:, verb:)
    fk = memory.public_send(fk_column)
    return (verb == "Created" ? "Created manually" : :skip) if fk.nil? && verb == "Created"
    return :skip if fk.nil? && verb == "Updated" && memory.created_by_chat_id.nil?
    return "Updated manually" if fk.nil? && verb == "Updated"

    return :source_deleted if association.nil?

    if verb == "Updated" && memory.created_by_chat_id == memory.last_updated_by_chat_id
      return :skip
    end

    title = association.title.presence || "chat ##{association.id}"
    "#{verb} in #{link_to(title, v3_chat_path(association))}"
  end
end
