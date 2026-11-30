# frozen_string_literal: true
require 'cinch'

# Ruby 3.x compatibility patch for Cinch 2.x
module Cinch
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

  module Utilities
    module Encoding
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

      def self.encode_outgoing(string, encoding)
        string = string.dup
        if encoding == :irc
          encoding = "UTF-8"
        end
        string.encode!(encoding, invalid: :replace, undef: :replace).force_encoding("ASCII-8BIT")
      end
    end
  end

  class Timer
    alias_method :orig_initialize, :initialize

    def initialize(bot, options, &block)
      @timer_auto_handlers = []
      auto_start = options.fetch(:start_automatically, true)
      auto_stop  = options.fetch(:stop_automatically, true)
      merged_options = options.merge(start_automatically: false, stop_automatically: false)
      orig_initialize(bot, merged_options, &block)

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

    alias_method :orig_stop, :stop
    def stop
      orig_stop
      if @bot && @bot.respond_to?(:handlers) && @timer_auto_handlers
        @timer_auto_handlers.each do |handler|
          @bot.handlers.unregister(handler) rescue nil
        end
        @timer_auto_handlers.clear
      end
    end
  end
end
