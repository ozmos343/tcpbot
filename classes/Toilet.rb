# encoding: utf-8
module Util
  class Toilet
    # IRC color palettes for toilet filters
    RAINBOW_COLORS = %w[04 07 08 09 11 12 06].freeze # red, orange, yellow, green, cyan, blue, purple
    METAL_COLORS   = %w[14 15 11 10 12 11 15 14].freeze # dark-gray, light-gray, cyan, teal, blue, cyan...

    class Font
      attr_reader :name, :hardblank, :height, :baseline, :max_length, :comment_lines, :chars

      def initialize(file_path)
        @file_path = file_path
        @name = File.basename(file_path).sub(/\.(tlf|flf)$/i, '')
        @chars = {}
        load_font!
      end

      def load_font!
        raw = File.binread(@file_path)
        lines = raw.encode('UTF-8', 'binary', invalid: :replace, undef: :replace, replace: '').lines
        header = lines[0]
        unless header =~ /^[tf]lf2a(.)\s+(\d+)\s+(\d+)\s+(\d+)\s+(-?\d+)\s+(\d+)/
          raise "Invalid FIGlet/TOIlet font header in #{@file_path}"
        end

        @hardblank = $1
        @height = $2.to_i
        @baseline = $3.to_i
        @max_length = $4.to_i
        @comment_lines = $6.to_i

        idx = 1 + @comment_lines

        # Standard ASCII characters 32 (space) through 126 (~)
        (32..126).each do |cp|
          break if idx + @height > lines.length
          char_matrix = []
          @height.times do |h|
            line = lines[idx + h].chomp("\r\n").chomp("\n")
            marker = line[-1]
            clean_line = marker ? line.gsub(/#{Regexp.escape(marker)}+$/, '') : line
            char_matrix << clean_line
          end
          @chars[cp] = char_matrix
          idx += @height
        end

        # Code-tagged extended characters (if any)
        while idx < lines.length
          tag_line = lines[idx].to_s.strip
          idx += 1
          next if tag_line.empty?
          if tag_line =~ /^(-?\d+|0x[0-9a-fA-F]+)\s*(.*)/
            raw_val = $1
            cp = raw_val.start_with?("0x", "0X") ? raw_val.to_i(16) : raw_val.to_i
            next if idx + @height > lines.length
            char_matrix = []
            @height.times do |h|
              line = lines[idx + h].chomp("\r\n").chomp("\n")
              marker = line[-1]
              clean_line = marker ? line.gsub(/#{Regexp.escape(marker)}+$/, '') : line
              char_matrix << clean_line
            end
            @chars[cp] = char_matrix if cp > 0
            idx += @height
          end
        end
      end

      def get_char(char)
        cp = char.ord
        matrix = @chars[cp] || @chars[char.upcase.ord] || @chars[32]
        matrix || Array.new(@height, " ")
      end
    end

    def initialize(fonts_dir = nil)
      @fonts_dir = fonts_dir || File.expand_path("../etc/fonts", __dir__)
      @fallback_dir = "/usr/share/figlet"
      @font_cache = {}
    end

    def available_fonts
      dirs = [@fonts_dir, @fallback_dir].select { |d| d && Dir.exist?(d) }
      found = []
      dirs.each do |d|
        Dir.glob("#{d}/*.{tlf,flf}").each do |f|
          found << File.basename(f).sub(/\.(tlf|flf)$/i, '')
        end
      end
      found.uniq.sort
    end

    def find_font_file(font_name)
      clean = font_name.to_s.strip.sub(/\.(tlf|flf)$/i, '')
      dirs = [@fonts_dir, @fallback_dir].select { |d| d && Dir.exist?(d) }
      dirs.each do |d|
        [".tlf", ".flf"].each do |ext|
          path = File.join(d, "#{clean}#{ext}")
          return path if File.exist?(path)
          # Case-insensitive search
          match = Dir.glob("#{d}/*#{ext}").find { |f| File.basename(f, ext).casecmp(clean).zero? }
          return match if match
        end
      end
      nil
    end

    def random_font_name
      fonts = available_fonts
      fonts.empty? ? 'standard' : fonts.sample
    end

    def get_font(font_name = 'standard')
      font_name = 'standard' if font_name.nil? || font_name.strip.empty?
      font_name = random_font_name if font_name.to_s.downcase == 'random' || font_name.to_s.downcase == 'rnd'
      cached = @font_cache[font_name.downcase]
      return cached if cached

      path = find_font_file(font_name)
      path ||= find_font_file('standard')
      path ||= find_font_file('slant')
      path ||= find_font_file('ascii9')

      raise "No suitable FIGlet/TOIlet font found for '#{font_name}'" unless path && File.exist?(path)

      font = Font.new(path)
      @font_cache[font_name.downcase] = font
      font
    end

    # Renders text with optional TOIlet filters and color formatting
    def render(text, font_name: 'standard', filters: [], format: :irc)
      font = get_font(font_name)
      filters = Array(filters).map(&:to_s).map(&:downcase)

      # 1. Base character composition
      rows = Array.new(font.height) { "" }
      text.to_s.each_char do |ch|
        matrix = font.get_char(ch)
        font.height.times do |h|
          rows[h] << (matrix[h] || "")
        end
      end

      # Replace hardblank with spaces
      rows = rows.map { |r| r.gsub(font.hardblank, ' ') }

      # 2. Filter: crop (strip empty top/bottom rows)
      if filters.include?('crop')
        while rows.first && rows.first.strip.empty?
          rows.shift
        end
        while rows.last && rows.last.strip.empty?
          rows.pop
        end
      end

      # 3. Filter: flip (horizontal mirror)
      if filters.include?('flip')
        rows = rows.map(&:reverse)
      end

      # 4. Filter: flop (vertical mirror)
      if filters.include?('flop')
        rows = rows.reverse
      end

      # 5. Filter: border
      if filters.include?('border')
        max_w = rows.map(&:length).max || 0
        padded = rows.map { |r| r.ljust(max_w) }
        top_bar    = "┌" + ("─" * (max_w + 2)) + "┐"
        bottom_bar = "└" + ("─" * (max_w + 2)) + "┘"
        bordered = [top_bar]
        padded.each do |row|
          bordered << "│ #{row} │"
        end
        bordered << bottom_bar
        rows = bordered
      end

      # 6. Coloring filter: rainbow or metal
      if filters.include?('rainbow') && format == :irc
        rows = apply_irc_palette(rows, RAINBOW_COLORS)
      elsif filters.include?('metal') && format == :irc
        rows = apply_irc_palette(rows, METAL_COLORS)
      end

      rows
    end

    private

    def apply_irc_palette(rows, palette)
      max_w = rows.map(&:length).max || 0
      return rows if max_w == 0

      # Column-based color rotation
      rows.map do |row|
        out = ""
        current_col = -1
        row.each_char.with_index do |ch, x|
          if ch == ' ' || ch == "\t"
            out << ch
            next
          end
          # Shift color every 2 characters horizontally
          pal_idx = (x / 2) % palette.length
          color_code = palette[pal_idx]
          if color_code != current_col
            out << "\x03#{color_code}"
            current_col = color_code
          end
          out << ch
        end
        out << "\x03" unless current_col == -1 # Reset color at line end
        out
      end
    end
  end
end
