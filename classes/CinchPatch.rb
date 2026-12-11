# frozen_string_literal: true
require 'cinch'

# Ruby 3.x compatibility patch for Cinch 2.x
# Reload-safety note: patches here use reopening + {Module#prepend}, never
# +alias_method+ chains. HotReloader re-evaluates files, and an alias chain
# would wrap itself on every reload until SystemStackError (see AGENTS.md).
module Cinch
  # Logger reopened only to fix Ruby 3 keyword separation in +String#encode+; formatting and mutex behaviour stay Cinch's.
  class Logger
    # Fix Ruby 3 keyword arguments separation in String#encode
    def log(messages, event = :debug, level = event)
      return unless will_log?(level)
      @mutex.synchronize do
        Array(messages).each do |message|
          message = format_general(message)
          message = format_message(message, event)

          next if message.nil?
          begin
            @output.puts message.encode(Encoding.find("locale"), invalid: :replace, undef: :replace)
          rescue => e
            @output.puts message.to_s
          end
        end
      end
    end
  end

  # Namespace mirror of Cinch's own utilities so the encoding overrides below land where Cinch looks them up.
  module Utilities
    # IRC wire encoding boundary. Incoming bytes are untrusted and frequently not
    # valid UTF-8, so decoding replaces rather than raises: a malformed line must
    # never take down a handler thread.
    module Encoding
      # @param string [String] raw bytes from the socket (not mutated)
      # @param encoding [Symbol, String] +:irc+ means "assume UTF-8, scrub invalid"
      # @return [String] validly-encoded text safe for regex matching and SQLite
      def self.encode_incoming(string, encoding)
        string = string.dup
        if encoding == :irc
          string.force_encoding("UTF-8").encode!(invalid: :replace, undef: :replace)
          string = string.chars.select(&:valid_encoding?).join
        else
          string.force_encoding(encoding).encode!(invalid: :replace, undef: :replace)
          string = string.chars.select(&:valid_encoding?).join
        end
        string
      end

      # @param string [String] text to send (not mutated)
      # @param encoding [Symbol, String] +:irc+ is sent as UTF-8
      # @return [String] ASCII-8BIT bytes for the socket, unrepresentable chars replaced
      def self.encode_outgoing(string, encoding)
        string = string.dup
        if encoding == :irc
          encoding = "UTF-8"
        end
        string.encode!(encoding, invalid: :replace, undef: :replace).force_encoding("ASCII-8BIT")
      end
    end
  end

  # Defers Cinch timer auto-start/stop to connect/disconnect events.
  # Prepended (not aliased) so hot reloads cannot stack wrappers.
  module TimerPatch
    # Captures the caller's auto-start/stop intent, constructs the timer inert,
    # then re-arms that intent as bot event handlers.
    # @param bot [Cinch::Bot]
    # @param options [Hash] Cinch timer options; +:start_automatically+ and
    #   +:stop_automatically+ default to true
    def initialize(bot, options, &block)
      @timer_auto_handlers = []
      auto_start = options.fetch(:start_automatically, true)
      auto_stop  = options.fetch(:stop_automatically, true)
      merged_options = options.merge(start_automatically: false, stop_automatically: false)
      super(bot, merged_options, &block)

      if auto_start
        @timer_auto_handlers << bot.on(:connect, //, self) do |m, timer|
          timer.start
        end
      end

      if auto_stop
        @timer_auto_handlers << bot.on(:disconnect, //, self) do |m, timer|
          timer.stop
        end
      end
    end

    # Stops the timer and unregisters its connect/disconnect handlers so a stopped timer cannot resurrect on reconnect.
    def stop
      super
      if @bot && @bot.respond_to?(:handlers) && @timer_auto_handlers
        @timer_auto_handlers.each do |handler|
          @bot.handlers.unregister(handler) rescue nil
        end
        @timer_auto_handlers.clear
      end
    end
  end

  # Cinch::Timer with {TimerPatch} prepended exactly once, however often this file is reloaded.
  class Timer
    prepend TimerPatch unless ancestors.include?(TimerPatch)
  end
end
