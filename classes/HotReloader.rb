#!/usr/bin/env ruby

require 'pathname'
require 'set'

# Shared bot namespace; see classes/Util.rb for the storage and bot-family surfaces that live alongside the reloader.
module Util
  # Zero-downtime reload of classes/ and plugins/. Every reload syntax-checks
  # all target files first and aborts untouched on any error, so a broken edit
  # never takes the running bot down with it. Reloaded code must therefore be
  # idempotent: prepend patches, deduplicate Cinch matchers/listeners, and
  # expect class bodies to run again (see AGENTS.md).
  class HotReloader
    # @return [HotReloader] process-wide singleton; one watcher/reload pipeline per bot process
    def self.instance
      @@instance ||= new
    end

    # Captures reload roots relative to this file so reloads work from any working directory.
    def initialize
      @base_dir = File.expand_path("..", __dir__)
      @classes_dir = File.join(@base_dir, "classes")
      @plugins_dir = File.join(@base_dir, "plugins")
      @debounce_seconds = 2.0
      @watching = false
      @last_mtimes = {}
      @last_atimes = {}
      @pending_changes = Set.new
      @last_change_detected = nil
      @mutex = Mutex.new
    end

    # Syntax check a single ruby file without executing it
    def check_syntax(path)
      return [false, "File not found: #{path}"] unless File.exist?(path)

      begin
        RubyVM::InstructionSequence.compile_file(path)
        [true, nil]
      rescue SyntaxError => e
        [false, e.message]
      rescue => e
        [false, "#{e.class}: #{e.message}"]
      end
    end

    # Scan and syntax check all files in classes/ and plugins/
    def validate_all
      errors = []
      files = target_files

      files.each do |file|
        valid, err = check_syntax(file)
        unless valid
          errors << "#{File.basename(file)}: #{err}"
        end
      end

      [errors.empty?, errors]
    end

    # Core reload pipeline
    def reload_all(trigger = "manual")
      puts "\n[HotReloader] >>> Hot-reload initiated via #{trigger} <<<"

      # 1. Syntax check all files first
      valid, errors = validate_all
      unless valid
        puts "[HotReloader] ERROR: Syntax validation failed! Aborting reload to preserve running state."
        errors.each { |err| puts "  - #{err}" }
        return [false, "Syntax errors detected:\n" + errors.join("\n")]
      end

      # 2. Reload core classes
      core_files = Dir.glob(File.join(@classes_dir, "*.rb")).reject { |f| f.end_with?("disabled") }
      core_count = 0
      core_files.each do |core|
        begin
          load core
          core_count += 1
        rescue => e
          puts "[HotReloader] Error reloading #{File.basename(core)}: #{e}"
        end
      end
      puts "[HotReloader] Reloaded #{core_count}/#{core_files.length} core files."

      # 3. Reload plugins on all active bot instances
      bots = []
      begin
        bots = ::Util::BotFamily.instance.all
      rescue => e
        puts "[HotReloader] Failed to get bots from BotFamily: #{e.class}: #{e.message}"
      end
      bots.each do |ibot|
        ibot.reload_plugins if ibot.respond_to?(:reload_plugins)
      end

      msg = "Successfully hot-reloaded #{core_count} core files and plugins across #{bots.length} active bot(s). (Trigger: #{trigger})"
      puts "[HotReloader] #{msg}\n"
      [true, msg]
    end

    # Setup OS signal handlers (SIGHUP, SIGUSR1)
    def setup_signals
      ['HUP', 'USR1'].each do |sig|
        begin
          Signal.trap(sig) do
            puts "\n[HotReloader] Caught signal SIG#{sig}!"
            Thread.new do
              reload_all("SIG#{sig}")
            end
          end
          puts "[HotReloader] Signal handler for SIG#{sig} registered (kill -#{sig} #{Process.pid})."
        rescue ArgumentError
          # Signal not supported on this platform (e.g. Windows native)
        end
      end
    end

    # Background file watcher with intelligent access/modify debouncing
    def start_watcher(debounce: 2.0)
      return if @watching

      @debounce_seconds = debounce
      @watching = true
      snapshot_times

      Thread.new do
        puts "[HotReloader] File watcher active. Monitoring classes/ and plugins/ (debounce: #{@debounce_seconds}s)..."
        loop do
          begin
            check_for_modifications
            sleep 0.5
          rescue => e
            puts "[HotReloader] Watcher error: #{e}"
            sleep 1.0
          end
        end
      end
    end

    private

    # @return [Array<String>] top-level classes/*.rb + plugins/*.rb (disabled/ and wip/ are deliberately excluded)
    def target_files
      classes = Dir.glob(File.join(@classes_dir, "*.rb"))
      plugins = Dir.glob(File.join(@plugins_dir, "*.rb"))
      classes + plugins
    end

    # Baselines mtimes/atimes so only edits after watcher start trigger a reload.
    def snapshot_times
      target_files.each do |file|
        begin
          stat = File.stat(file)
          @last_mtimes[file] = stat.mtime.to_f
          @last_atimes[file] = stat.atime.to_f
        rescue
          # File might be temporarily locked or deleted
        end
      end
    end

    # Debounce step: reloads only after the quiet window elapses and no file was just accessed, so a half-written save is never loaded.
    def check_for_modifications
      now = Time.now.to_f
      detected_now = []

      target_files.each do |file|
        begin
          stat = File.stat(file)
          last_m = @last_mtimes[file] || 0
          cur_m = stat.mtime.to_f

          if cur_m > last_m
            @last_mtimes[file] = cur_m
            @last_atimes[file] = stat.atime.to_f
            detected_now << File.basename(file)
          end
        rescue
          # File may be mid-write or locked
        end
      end

      @mutex.synchronize do
        if !detected_now.empty?
          @pending_changes.merge(detected_now)
          @last_change_detected = now
          puts "[HotReloader] Change detected in: #{detected_now.join(', ')}. Waiting #{@debounce_seconds}s for writes to settle..."
        elsif @last_change_detected && (now - @last_change_detected >= @debounce_seconds)
          # Debounce window has elapsed quietly! Check access times to ensure no active write locks
          settled = true
          target_files.each do |file|
            begin
              stat = File.stat(file)
              # If file was accessed within 0.5s, wait a moment more
              if (now - stat.atime.to_f) < 0.5
                settled = false
                break
              end
            rescue
            end
          end

          if settled
            changed_list = @pending_changes.to_a
            @pending_changes.clear
            @last_change_detected = nil
            reload_all("FileWatcher: #{changed_list.join(', ')}")
          end
        end
      end
    end
  end
end
