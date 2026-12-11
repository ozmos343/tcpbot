# frozen_string_literal: true

require_relative '../classes/BaseTool'
require_relative '../classes/Sandbox'

# AI tool namespace; ToolManager discovers BaseTool subclasses from this directory at boot.
module Tools
  # FileOpsTool
  #
  # Allows the AI model to directly read, write, list, and delete files
  # within the sandboxed Linux filesystem without requiring shell execution.
  class FileOpsTool < BaseTool
    # Tool identifier the model calls; must stay stable, sessions may reference it in history.
    # @return [String]
    def self.name
      'file_ops'
    end

    # Model-facing description: this text is prompt surface, written for the model, not for humans.
    # @return [String]
    def self.description
      'Directly reads, writes, lists, or deletes files within the sandboxed Linux filesystem. ' \
      'Use this to inspect files, edit code or configs, save program outputs, or list directories.'
    end

    # JSON Schema for arguments; capability-gated upstream -- only sent to models whose live capabilities include tool calling.
    # @return [Hash]
    def self.parameters
      {
        type: 'object',
        properties: {
          action: {
            type: 'string',
            enum: %w[read write list delete],
            description: 'Action to perform: "read" to read file content, "write" to create/overwrite, "list" to list directory, "delete" to remove.'
          },
          path: {
            type: 'string',
            description: 'File or directory path relative to sandbox root (e.g. "home/markus/script.py", "etc/os-release")'
          },
          content: {
            type: 'string',
            description: 'The text content to write (required if action is "write")'
          }
        },
        required: %w[action path]
      }
    end

    # All paths resolve inside the sandbox root via Util::Sandbox; traversal outside it is refused there, not here.
    # @param args [Hash] 'action' (read/write/list/delete), 'path', 'content' for write
    # @param context [Hash] caller context
    # @return [String] result or [Error: ...] text for the model
    def execute(args, context = {})
      action = (args['action'] || args[:action]).to_s.downcase.strip
      path = (args['path'] || args[:path]).to_s.strip
      content = args['content'] || args[:content]

      return "[Error: path cannot be empty]" if path.empty?

      case action
      when 'read'
        ok, res = Util::Sandbox.read_file(path)
        ok ? "=== File: #{path} ===\n#{res}" : "[Error: #{res}]"
      when 'write'
        return "[Error: content is required for write action]" if content.nil?
        ok, res = Util::Sandbox.write_file(path, content.to_s)
        ok ? "[Success: #{res}]" : "[Error: #{res}]"
      when 'list'
        ok, res = Util::Sandbox.list_files(path)
        ok ? "=== Directory: #{path} (#{res.length} entries) ===\n#{res.join("\n")}" : "[Error: #{res}]"
      when 'delete'
        ok, res = Util::Sandbox.delete_file(path)
        ok ? "[Success: #{res}]" : "[Error: #{res}]"
      else
        "[Error: Unknown action '#{action}'. Valid actions: read, write, list, delete]"
      end
    end
  end
end
