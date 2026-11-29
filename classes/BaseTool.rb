# frozen_string_literal: true

module Tools
  # BaseTool
  #
  # Abstract base class for all AI tools.
  # Subclasses in `tools/` implement `name`, `description`, `parameters`, and `execute`.
  class BaseTool
    # The unique identifier of the tool for LLM function calling
    # @return [String]
    def self.name
      raise NotImplementedError, "#{self} must implement .name"
    end

    # High-level description of what the tool accomplishes
    # @return [String]
    def self.description
      raise NotImplementedError, "#{self} must implement .description"
    end

    # JSON Schema definition for arguments
    # @return [Hash]
    def self.parameters
      {
        type: 'object',
        properties: {},
        required: []
      }
    end

    # Formats the tool specification for the OpenAI / CloudInference function calling API
    # @return [Hash]
    def self.to_schema
      {
        type: 'function',
        function: {
          name: name,
          description: description,
          parameters: parameters
        }
      }
    end

    # Executes the tool action with the given parsed arguments.
    #
    # @param args [Hash] Parsed JSON arguments from the LLM
    # @param context [Hash] Execution context (:server, :channel, :user, :session)
    # @return [String] Result string returned to the LLM
    def execute(args, context = {})
      raise NotImplementedError, "#{self.class} must implement #execute"
    end
  end
end
