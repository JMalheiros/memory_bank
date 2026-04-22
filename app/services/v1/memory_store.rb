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

    private

    def parse(_raw)
      []  # Real parser arrives in Task 8
    end
  end
end
