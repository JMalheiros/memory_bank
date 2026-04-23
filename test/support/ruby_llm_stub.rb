require "ostruct"
require "securerandom"

module RubyLLMStub
  class Turn
    attr_reader :tool_calls, :final_reply

    def initialize
      @tool_calls = []
      @final_reply = ""
    end

    def tool_call(tool_class, **args)
      @tool_calls << {tool_class: tool_class, args: args}
    end

    def reply(text) = @final_reply = text
  end

  class ScriptedChat
    def initialize(chat_record, script)
      @chat = chat_record
      @script = script
    end

    def ask(content)
      user_message = @chat.messages.create!(role: "user", content: content)

      assistant = @chat.messages.create!(role: "assistant", content: @script.final_reply)
      @script.tool_calls.each do |tc|
        tool = RubyLLMStub.build_tool(tc[:tool_class], chat: @chat, message: user_message)
        tool.execute(**tc[:args])
        assistant.tool_calls.create!(
          tool_call_id: "call_#{SecureRandom.hex(8)}",
          name: tool.name,
          arguments: tc[:args].transform_keys(&:to_s)
        )
      end

      OpenStruct.new(
        content: @script.final_reply,
        tool_calls: @script.tool_calls.map { |tc| {name: tc[:tool_class].new.name, arguments: tc[:args]} }
      )
    end
  end

  @scripts = {}
  @consolidation_scripts = {}

  class << self
    def script(agent_class, &block)
      turn = Turn.new
      block.call(turn)
      @scripts[agent_class] = turn

      agent_class.singleton_class.send(:alias_method, :__original_find, :find) unless agent_class.singleton_class.method_defined?(:__original_find)
      agent_class.define_singleton_method(:find) do |id, **|
        chat = Chat.find(id)
        ScriptedChat.new(chat, RubyLLMStub.scripts[agent_class])
      end
    end

    def reset!(agent_class)
      @scripts.delete(agent_class)
      if agent_class.singleton_class.method_defined?(:__original_find)
        agent_class.singleton_class.send(:alias_method, :find, :__original_find)
        agent_class.singleton_class.send(:remove_method, :__original_find)
      end
    end

    def scripts = @scripts

    def script_consolidation(agent_class, &block)
      turn = Turn.new
      block.call(turn)
      @consolidation_scripts[agent_class] = turn

      unless agent_class.singleton_class.method_defined?(:__original_consolidate!)
        agent_class.singleton_class.send(:alias_method, :__original_consolidate!, :consolidate!)
      end

      agent_class.define_singleton_method(:consolidate!) do |**kwargs|
        chat     = kwargs[:chat]
        boundary = kwargs[:boundary] || kwargs[:boundary_user_count]
        turn     = RubyLLMStub.consolidation_scripts[agent_class]
        boundary_msg = agent_class.respond_to?(:boundary_message) ? agent_class.boundary_message(chat: chat, boundary: boundary) : nil
        results = turn.tool_calls.map do |tc|
          tool = RubyLLMStub.build_tool(tc[:tool_class], chat: chat, message: boundary_msg)
          tool.execute(**tc[:args])
        end
        RubyLLMStub.aggregate(results)
      end
    end

    def reset_consolidation!(agent_class)
      @consolidation_scripts.delete(agent_class)
      if agent_class.singleton_class.method_defined?(:__original_consolidate!)
        agent_class.singleton_class.send(:alias_method, :consolidate!, :__original_consolidate!)
        agent_class.singleton_class.send(:remove_method, :__original_consolidate!)
      end
    end

    def consolidation_scripts = @consolidation_scripts

    # Constructs a tool instance, passing `provenance:` only when the tool's
    # initializer accepts that kwarg. Backward-compatible with V1/V2 tools
    # whose `initialize` takes no arguments.
    def build_tool(tool_class, chat:, message:)
      params = tool_class.instance_method(:initialize).parameters
      if params.any? { |_, name| name == :provenance }
        tool_class.new(provenance: -> { {chat_id: chat&.id, message_id: message&.id} })
      else
        tool_class.new
      end
    end

    # Mirrors V2/V3 ConsolidationAgent.aggregate so tests never depend on real LLM output.
    def aggregate(results)
      saves   = results.count { |r| r[:ok] && r[:created] == true }
      updates = results.count { |r| r[:ok] && r[:created] == false && !r[:skipped] && r.key?(:created) }
      deletes = results.count { |r| r[:ok] && !r.key?(:created) }

      operations = results.select { |r| r[:ok] }.map do |r|
        op = if r.key?(:created)
          r[:skipped] ? nil : (r[:created] ? "save" : "update")
        else
          "delete"
        end
        op && {op: op, type: r[:type], slug: r[:slug]}
      end.compact

      {saves_count: saves, updates_count: updates, deletes_count: deletes, summary_operations: operations}
    end
  end
end
