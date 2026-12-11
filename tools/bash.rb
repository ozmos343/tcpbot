# frozen_string_literal: true

require_relative '../classes/BaseTool'
require_relative '../classes/Sandbox'

# AI tool namespace; ToolManager discovers BaseTool subclasses from this directory at boot.
module Tools
  # BashTool
  #
  # Allows the AI model to execute shell commands, run python/ruby scripts,
  # process data, and operate within the sandboxed MarkusOS Linux system.
  class BashTool < BaseTool
    # Tool identifier the model calls; must stay stable, sessions may reference it in history.
    # @return [String]
    def self.name
      'bash'
    end

    # Model-facing description: this text is prompt surface, written for the model, not for humans.
    # @return [String]
    def self.description
      'Executes shell commands inside the sandboxed MarkusOS Linux environment. ' \
      'Use this to run bash commands, python3 scripts, compile and run programs, ' \
      'test code, inspect the filesystem, and operate a complete conceptual Linux system.'
    end

    # JSON Schema for arguments; capability-gated upstream -- only sent to models whose live capabilities include tool calling.
    # @return [Hash]
    def self.parameters
      {
        type: 'object',
        properties: {
          command: {
            type: 'string',
            description: 'The shell command line to execute (e.g. "ls -la", "python3 -c \"...\"", "cat file.txt")'
          },
          cwd: {
            type: 'string',
            description: 'Optional working directory within the sandbox (default: "home/markus")'
          }
        },
        required: ['command']
      }
    end

    # Runs inside Util::Sandbox (timeout, output caps, blocked patterns); the model never gets a host shell.
    # @param args [Hash] 'command' required, 'cwd' sandbox-relative
    # @param context [Hash] caller context (server/target/session)
    # @return [String] status line plus capped output, errors as text the model can react to
    def execute(args, context = {})
      cmd = (args['command'] || args[:command]).to_s.strip
      cwd = (args['cwd'] || args[:cwd]).to_s.strip
      cwd = nil if cwd.empty?

      return "[Error: command cannot be empty]" if cmd.empty?

      res = Util::Sandbox.exec_in_sandbox(cmd, cwd: cwd, timeout_sec: 15.0)

      status_line = res[:success] ? "Status: 0 (success)" : "Status: #{res[:exit_code]} (failed)"
      "#{status_line}\n#{res[:output]}"
    end
  end
end
