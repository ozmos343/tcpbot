# frozen_string_literal: true

require 'net/http'
require 'uri'
require 'nokogiri'
require 'json'
require_relative '../classes/BaseTool'

# AI tool namespace; ToolManager discovers BaseTool subclasses from this directory at boot.
module Tools
  # WebFetchTool
  #
  # Allows the AI model to make web requests and interpret web content.
  # Converts HTML pages into readable text/markdown, parses JSON responses,
  # and extracts page titles and summaries with SSRF protection.
  class WebFetchTool < BaseTool
    MAX_REDIRECTS = 3
    MAX_BYTES = 500_000 # 500 KB
    TIMEOUT = 10 # seconds

    BLOCKED_HOST_PATTERNS = [
      /\A127\./,
      /\A0\./,
      /\Alocalhost\z/i,
      /\A::1\z/,
      /\A10\./,
      /\A192\.168\./,
      /\A172\.(1[6-9]|2[0-9]|3[0-1])\./,
      /\A169\.254\./ # link-local / cloud metadata
    ].freeze

    # Tool identifier the model calls; must stay stable, sessions may reference it in history.
    # @return [String]
    def self.name
      'web_fetch'
    end

    # Model-facing description: this text is prompt surface, written for the model, not for humans.
    # @return [String]
    def self.description
      'Makes HTTP/HTTPS web requests and interprets web content. ' \
      'Use this to fetch web pages, read documentation, inspect live APIs, ' \
      'and parse online articles or text data.'
    end

    # JSON Schema for arguments; capability-gated upstream -- only sent to models whose live capabilities include tool calling.
    # @return [Hash]
    def self.parameters
      {
        type: 'object',
        properties: {
          url: {
            type: 'string',
            description: 'The target HTTP or HTTPS URL to fetch'
          },
          format: {
            type: 'string',
            enum: %w[text markdown json html],
            description: 'Output format (default: "text"). "text" extracts clean readable text; "json" prettifies JSON; "html" returns raw markup.'
          },
          method: {
            type: 'string',
            enum: %w[GET POST],
            description: 'HTTP method (default: "GET")'
          },
          body: {
            type: 'string',
            description: 'Optional request body for POST requests'
          }
        },
        required: ['url']
      }
    end

    # SSRF gate runs before any request: private/loopback/link-local hosts are refused, and redirects are re-checked in {#fetch_url} so a public URL cannot bounce into the LAN.
    # @param args [Hash] 'url' required; 'format', 'method', 'body' optional
    # @param context [Hash] caller context
    # @return [String] interpreted content or [Error: ...] text for the model
    def execute(args, context = {})
      raw_url = (args['url'] || args[:url]).to_s.strip
      format = (args['format'] || args[:format] || 'text').to_s.downcase.strip
      method = (args['method'] || args[:method] || 'GET').to_s.upcase.strip
      body = args['body'] || args[:body]

      return "[Error: URL cannot be empty]" if raw_url.empty?

      uri = URI.parse(raw_url) rescue nil
      return "[Error: Invalid URL '#{raw_url}']" unless uri && uri.is_a?(URI::HTTP)
      return "[Error: Only http and https protocols are supported]" unless %w[http https].include?(uri.scheme)

      # SSRF validation
      if BLOCKED_HOST_PATTERNS.any? { |pat| uri.host =~ pat }
        return "[Error: Access to private or local loopback addresses is prohibited for security]"
      end

      fetch_url(uri, method: method, body: body, format: format)
    end

    private

    # Bounded fetch: redirect cap, per-hop SSRF re-check, byte cap, fixed timeout. Failures return text, never raise into the tool loop.
    def fetch_url(uri, method: 'GET', body: nil, format: 'text', redirects_left: MAX_REDIRECTS)
      return "[Error: Too many redirects]" if redirects_left < 0

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = (uri.scheme == 'https')
      http.open_timeout = TIMEOUT
      http.read_timeout = TIMEOUT

      req_class = (method == 'POST') ? Net::HTTP::Post : Net::HTTP::Get
      req = req_class.new(uri.request_uri)
      req['User-Agent'] = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36 extendobot/3.0'
      req['Accept'] = 'text/html,application/xhtml+xml,application/json,text/plain;q=0.9,*/*;q=0.8'

      if method == 'POST' && body
        req['Content-Type'] ||= 'application/json'
        req.body = body.is_a?(String) ? body : JSON.generate(body)
      end

      res = http.request(req)

      if res.is_a?(Net::HTTPRedirection) && res['location']
        new_uri = URI.join(uri.to_s, res['location'])
        if BLOCKED_HOST_PATTERNS.any? { |pat| new_uri.host =~ pat }
          return "[Error: Redirected to forbidden host]"
        end
        return fetch_url(new_uri, method: 'GET', format: format, redirects_left: redirects_left - 1)
      end

      content_type = res['content-type'].to_s.downcase
      raw_body = res.body.to_s

      if raw_body.bytesize > MAX_BYTES
        raw_body = raw_body.byteslice(0, MAX_BYTES) + "\n... [content truncated: exceeded 500 KB limit]"
      end

      interpret_content(uri, res.code, content_type, raw_body, format)
    rescue Net::OpenTimeout, Net::ReadTimeout
      "[Error: Request to #{uri} timed out after #{TIMEOUT} seconds]"
    rescue => e
      "[Fetch error for #{uri}: #{e.class}: #{e.message}]"
    end

    # Reduces HTML/JSON/text to a model-sized preview (scripts/nav stripped, length capped) so one fetch cannot blow the context window.
    def interpret_content(uri, status_code, content_type, raw_body, format)
      header = "[HTTP #{status_code}] #{uri} (#{content_type})"

      if format == 'html'
        return "#{header}\n#{raw_body}"
      end

      if content_type.include?('json') || format == 'json'
        begin
          parsed = JSON.parse(raw_body)
          prettified = JSON.pretty_generate(parsed)
          return "#{header}\n#{prettified}"
        rescue JSON::ParserError
          # Fall through to text
        end
      end

      if content_type.include?('html') || raw_body.include?('<html') || raw_body.include?('<!DOCTYPE')
        doc = Nokogiri::HTML(raw_body)
        title = doc.title&.strip
        title_str = title && !title.empty? ? "Title: #{title}\n" : ""

        # Remove non-content elements
        doc.css('script, style, noscript, nav, footer, aside, svg, header').remove

        # Extract text or structured paragraphs
        paragraphs = []
        doc.css('h1, h2, h3, h4, p, li, pre, code').each do |node|
          text = node.text.strip.gsub(/\s+/, ' ')
          paragraphs << text unless text.empty?
        end

        body_text = paragraphs.empty? ? doc.text.gsub(/\s+/, ' ').strip : paragraphs.join("\n\n")

        if body_text.length > 4000
          body_text = body_text[0...4000] + "\n... [text truncated: 4,000 char preview limit]"
        end

        "#{header}\n#{title_str}\n#{body_text}"
      else
        # Plain text
        cleaned = raw_body.strip
        cleaned = cleaned[0...4000] + "\n... [truncated]" if cleaned.length > 4000
        "#{header}\n\n#{cleaned}"
      end
    end
  end
end
