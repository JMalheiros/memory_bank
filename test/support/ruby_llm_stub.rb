require "ostruct"
require "securerandom"

# Replaces V1::ChatAgent.find with a scripted stub so controller and system
# tests never hit the real LLM. Usage:
#
#   RubyLLMStub.script(V1::ChatAgent) do |turn|
#     turn.tool_call V1::Tools::SaveMemory, type: "user", slug: "role",
#                    description: "Senior Ruby engineer", body: "Works at CM42."
#     turn.reply "Saved that to your user memories."
#   end
#
#   V1::ChatAgent.find(chat.id).ask("...")  # runs the script; no network call
#
# Call RubyLLMStub.reset!(V1::ChatAgent) in teardown.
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
      @chat.messages.create!(role: "user", content: content)

      assistant = @chat.messages.create!(role: "assistant", content: @script.final_reply)
      @script.tool_calls.each do |tc|
        tool = tc[:tool_class].new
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
  end
end
