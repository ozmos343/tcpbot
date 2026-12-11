# frozen_string_literal: true

require 'singleton'
require 'json'
require_relative 'BaseTool'
require_relative 'Util'

# ToolManager
#
# Manages dynamic AI tool discovery, registration, schema generation,
# and safe dispatching across conversational sessions and cloud inference providers.
class ToolManager
  include Singleton

  attr_reader :tools

  # Discovers tools immediately so the first AI turn already has its schema list; a broken tool file logs and is skipped, never fatal.
  def initialize
    @tools = {} # name => instance
    @tools_dir = File.expand_path('../tools', __dir__)
    load_tools!
  end

  # Dynamically requires and registers all tool definitions from the tools/ directory.
  def load_tools!
    @tools.clear
    return unless Dir.exist?(@tools_dir)

    Dir.glob(File.join(@tools_dir, '*.rb')).each do |file|
      begin
        load file
      rescue => e
        puts "[ToolManager] Error loading tool file #{file}: #{e.message}"
      end
    end

    # Register all subclasses of Tools::BaseTool
    Tools::BaseTool.subclasses.each do |klass|
      tool_name = klass.name
      next if tool_name.nil? || tool_name.empty?
      @tools[tool_name] = klass.new
    end
    puts "[ToolManager] Registered #{@tools.length} AI tools: #{@tools.keys.join(', ')}"
  end

  # Returns OpenAI-formatted function calling specifications for active tools.
  #
  # @param server [String] IRC server identifier
  # @param target [String] Channel name or PM nick
  # @return [Array<Hash>] Tool specifications
  def active_tool_definitions(server, target)
    @tools.values.map { |t| t.class.to_schema }
  end

  # Executes a tool by name with provided arguments and context.
  #
  # @param name [String] Tool identifier
  # @param args [Hash] Parsed JSON arguments
  # @param context [Hash] Execution context
  # @return [String] Output string
  def execute(name, args, context = {})
    tool = @tools[name.to_s.strip]
    return "[Error: Unknown tool '#{name}']" unless tool

    begin
      result = tool.execute(args, context)
      result.to_s
    rescue => e
      "[Tool execution error: #{e.class}: #{e.message}]"
    end
  end

  # Checks whether tool calling is enabled for a given channel/PM.
  def tools_enabled?(server, target, session_name = nil)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip

    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'server' => server, 'key' => "ai_tools_#{target}" }).first
    row ||= conf.find({ 'server' => server, 'key' => "ai_tools_default" }).first

    return true if row.nil? # default to enabled
    val = row['val'].to_s.downcase.strip
    !%w[0 false off disable disabled].include?(val)
  end

  # Toggles tool calling for a given channel or PM.
  def set_tools_enabled(server, target, enabled)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    val = enabled ? 'on' : 'off'

    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.update_one(
      { 'server' => server, 'key' => "ai_tools_#{target}" },
      { 'val' => val },
      upsert: true
    )
    val
  end

  # Returns human-readable summary of loaded tools.
  def list_tools
    @tools.map do |name, inst|
      {
        name: name,
        description: inst.class.description,
        parameters: inst.class.parameters
      }
    end
  end
end
