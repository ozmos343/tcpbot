# encoding: utf-8
module Util
  # Pure-Ruby FIGlet/TOIlet renderer: parses .flf/.tlf fonts and composes banners with spec kerning/smushing, emitting IRC colour codes instead of shelling out to toilet/figlet binaries.
  class Toilet
    # IRC color palettes for toilet filters
    RAINBOW_COLORS = %w[04 07 08 09 11 12 06].freeze # red, orange, yellow, green, cyan, blue, purple
    METAL_COLORS   = %w[14 15 11 10 12 11 15 14].freeze # dark-gray, light-gray, cyan, teal, blue, cyan...

    # Parsed FIGlet/TOIlet font: header metrics plus per-codepoint glyph matrices.
    class Font
      attr_reader :name, :hardblank, :height, :baseline, :max_length,
                  :old_layout, :comment_lines, :print_direction, :full_layout, :chars

      # @param file_path [String] .flf/.tlf font file; parsed eagerly, raises on a bad header
      def initialize(file_path)
        @file_path = file_path
        @name = File.basename(file_path).sub(/\.(tlf|flf)$/i, '')
        @chars = {}
        load_font!
      end

      # Parses header, the ASCII 32..126 glyph block, and any code-tagged extended glyphs; endmark handling follows the FIGlet spec.
      def load_font!
        raw = File.binread(@file_path)
        lines = raw.encode('UTF-8', 'binary', invalid: :replace, undef: :replace, replace: '').lines
        header = lines[0]
        unless header =~ /^[tf]lf2a(.)\s+(\d+)\s+(\d+)\s+(\d+)\s+(-?\d+)\s+(\d+)(?:\s+(-?\d+)\s+(-?\d+))?/
          raise "Invalid FIGlet/TOIlet font header in #{@file_path}"
        end

        @hardblank = $1
        @height = $2.to_i
        @baseline = $3.to_i
        @max_length = $4.to_i
        @old_layout = $5.to_i
        @comment_lines = $6.to_i
        @print_direction = $7 ? $7.to_i : 0
        @full_layout = $8 ? $8.to_i : nil

        idx = 1 + @comment_lines

        # In FIGlet spec, the endmark is declared by the last character of the first line of char 32 (space)
        first_line = lines[idx].to_s.chomp("\r\n").chomp("\n")
        endmark = first_line[-1] || '@'

        # Standard ASCII characters 32 (space) through 126 (~)
        (32..126).each do |cp|
          break if idx + @height > lines.length
          char_matrix = []
          @height.times do |h|
            line = lines[idx + h].chomp("\r\n").chomp("\n")
            # Strip 1 endmark (or 2 if last line of character ends with double endmark)
            clean_line = if h == @height - 1 && line.end_with?("#{endmark}#{endmark}")
              line[0...-2]
            elsif line.end_with?(endmark)
              line[0...-1]
            else
              line
            end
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
              clean_line = if h == @height - 1 && line.end_with?("#{endmark}#{endmark}")
                line[0...-2]
              elsif line.end_with?(endmark)
                line[0...-1]
              else
                line
              end
              char_matrix << clean_line
            end
            @chars[cp] = char_matrix if cp > 0
            idx += @height
          end
        end
      end

      # Computes the effective smush & kerning mode bitmask
      def smush_mode
        if @full_layout
          return @full_layout
        end

        if @old_layout == 0
          64 # Kerning / fitting only
        elsif @old_layout == -1
          0  # Full width (no fitting, no smushing)
        elsif @old_layout > 0
          # Old layout bitmask: rules 1..6 (1, 2, 4, 8, 16, 32) + horizontal fitting (64)
          @old_layout | 64
        else
          64 # Default to kerning
        end
      end

      # @param char [String] single character
      # @return [Array<String>] glyph rows, falling back to uppercase then space so rendering never raises on odd input
      def get_char(char)
        cp = char.ord
        matrix = @chars[cp] || @chars[char.upcase.ord] || @chars[32]
        matrix || Array.new(@height, " ")
      end
    end

    # @param fonts_dir [String, nil] font directory; defaults to etc/fonts with /usr/share/figlet as fallback
    def initialize(fonts_dir = nil)
      @fonts_dir = fonts_dir || File.expand_path("../etc/fonts", __dir__)
      @fallback_dir = "/usr/share/figlet"
      @font_cache = {}
    end

    # @return [Array<String>] sorted unique font names across the bundled and system font dirs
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

    # Case-insensitive font lookup, .tlf preferred over .flf.
    # @param font_name [String] with or without extension
    # @return [String, nil] path or nil
    def find_font_file(font_name)
      clean = font_name.to_s.strip.sub(/\.(tlf|flf)$/i, '')
      dirs = [@fonts_dir, @fallback_dir].select { |d| d && Dir.exist?(d) }
      dirs.each do |d|
        [".tlf", ".flf"].each do |ext|
          path = File.join(d, "#{clean}#{ext}")
          return path if File.exist?(path)
          match = Dir.glob("#{d}/*#{ext}").find { |f| File.basename(f, ext).casecmp(clean).zero? }
          return match if match
        end
      end
      nil
    end

    # @return [String] a random available font, or 'standard' when none are installed
    def random_font_name
      fonts = available_fonts
      fonts.empty? ? 'standard' : fonts.sample
    end

    # Cached font loader; 'random'/'rnd' roll a font, unknown names degrade to standard/slant/ascii9 rather than failing the command.
    # @param font_name [String]
    # @return [Font]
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

    # Renders text with spec-compliant FIGlet/TOIlet kerning, smushing, and IRC formatting
    def render(text, font_name: 'standard', filters: [], format: :irc)
      font = get_font(font_name)
      filters = Array(filters).map(&:to_s).map(&:downcase)

      chars_to_render = text.to_s.chars
      return [] if chars_to_render.empty?

      # 1. Spec-compliant FIGlet kerning & smushing composition
      mode = font.smush_mode

      # Start with first character's matrix
      rows = font.get_char(chars_to_render.first).map(&:dup)

      chars_to_render[1..-1].each do |ch|
        next_matrix = font.get_char(ch)
        rows = append_char(rows, next_matrix, font, mode)
      end

      # Replace hardblanks with space AFTER kerning and smushing is complete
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

    # FIGlet smushing rules
    def smushem(ch1, ch2, hardblank, sm_mode)
      return ch2 if ch1.nil? || ch1 == ' '
      return ch1 if ch2.nil? || ch2 == ' '

      # Disallow smushing if either character is hardblank unless rule 6 (hardblank smushing: bit 32)
      if ch1 == hardblank || ch2 == hardblank
        if (sm_mode & 32) != 0 && ch1 == hardblank && ch2 == hardblank
          return hardblank
        end
        return nil
      end

      # Rule 1: EQUAL CHARACTERS (bit 1)
      if (sm_mode & 1) != 0 && ch1 == ch2
        return ch1
      end

      # Rule 2: UNDERSCORE (bit 2)
      if (sm_mode & 2) != 0
        underscores = "|/\\[]{}()<>"
        return ch2 if ch1 == '_' && underscores.include?(ch2)
        return ch1 if ch2 == '_' && underscores.include?(ch1)
      end

      # Rule 3: HIERARCHY (bit 4)
      # Hierarchy classes: | > /\ > [] > {} > () > <>
      if (sm_mode & 4) != 0
        h_classes = {
          '|' => 1,
          '/' => 2, '\\' => 2,
          '[' => 3, ']' => 3,
          '{' => 4, '}' => 4,
          '(' => 5, ')' => 5,
          '<' => 6, '>' => 6
        }
        c1_class = h_classes[ch1]
        c2_class = h_classes[ch2]
        if c1_class && c2_class && c1_class != c2_class
          return c1_class > c2_class ? ch1 : ch2
        end
      end

      # Rule 4: OPPOSITE BRACKET (bit 8)
      # [] -> |, {} -> |, () -> |
      if (sm_mode & 8) != 0
        pairs = [ ['[', ']'], ['{', '}'], ['(', ')'] ]
        pairs.each do |p1, p2|
          return '|' if (ch1 == p1 && ch2 == p2) || (ch1 == p2 && ch2 == p1)
        end
      end

      # Rule 5: BIG X (bit 16)
      # / and \ -> |, \ and / -> Y, > and < -> X
      if (sm_mode & 16) != 0
        return '|' if ch1 == '/' && ch2 == '\\'
        return 'Y' if ch1 == '\\' && ch2 == '/'
        return 'X' if ch1 == '>' && ch2 == '<'
      end

      # Universal horizontal smushing (bit 128 / 256)
      if (sm_mode & 128) != 0 || (sm_mode & 256) != 0
        return ch2
      end

      nil
    end

    # Determines the maximum allowable leftward shift between two character matrices
    def smush_amount(cur_rows, next_rows, font, sm_mode)
      # If neither fitting (64) nor smushing is enabled, full-width: 0 shift
      return 0 if (sm_mode & (64 | 1 | 2 | 4 | 8 | 16 | 32 | 128 | 256)) == 0

      max_shift = nil

      font.height.times do |h|
        c = cur_rows[h] || ""
        n = next_rows[h] || ""

        # Find trailing spaces on current row
        c_match = c.match(/( +)$/)
        t_spaces = c_match ? c_match[1].length : 0
        r_char = c.length > t_spaces ? c[c.length - t_spaces - 1] : nil

        # Find leading spaces on next row
        n_match = n.match(/^( +)/)
        l_spaces = n_match ? n_match[1].length : 0
        l_char = n.length > l_spaces ? n[l_spaces] : nil

        # If one row is completely empty, it can shift freely
        if r_char.nil? || l_char.nil?
          line_shift = c.length + n.length
        else
          line_shift = t_spaces + l_spaces
          # Check if sub-characters can smush by 1 extra column
          if (sm_mode & (1 | 2 | 4 | 8 | 16 | 32 | 128 | 256)) != 0
            smushed = smushem(r_char, l_char, font.hardblank, sm_mode)
            line_shift += 1 if smushed
          end
        end

        max_shift = line_shift if max_shift.nil? || line_shift < max_shift
      end

      max_shift = 0 if max_shift.nil? || max_shift < 0
      max_shift
    end

    # Appends next_rows to cur_rows with kerning/smushing shift
    def append_char(cur_rows, next_rows, font, sm_mode)
      shift = smush_amount(cur_rows, next_rows, font, sm_mode)

      merged = []
      font.height.times do |h|
        c = (cur_rows[h] || "").dup
        n = (next_rows[h] || "").dup

        if shift == 0
          merged << (c + n)
          next
        end

        overlap_start = c.length - shift
        if overlap_start < 0
          c = (" " * (-overlap_start)) + c
          overlap_start = 0
        end

        row_out = c[0...overlap_start]
        overlap_len = c.length - overlap_start

        overlap_len.times do |i|
          c_ch = c[overlap_start + i] || ' '
          n_ch = n[i] || ' '
          if c_ch == ' '
            row_out << n_ch
          elsif n_ch == ' '
            row_out << c_ch
          else
            sm = smushem(c_ch, n_ch, font.hardblank, sm_mode)
            row_out << (sm || n_ch)
          end
        end

        row_out << (n[overlap_len..-1] || "")
        merged << row_out
      end
      merged
    end

    # Column-rotated mIRC colouring (colour shifts every two columns) with a reset at each line end so colour cannot bleed into following chat.
    # @param rows [Array<String>]
    # @param palette [Array<String>] mIRC colour codes
    # @return [Array<String>]
    def apply_irc_palette(rows, palette)
      max_w = rows.map(&:length).max || 0
      return rows if max_w == 0

      # Column-based color rotation matching TOIlet/libcaca 2D coordinates
      rows.map do |row|
        out = +""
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
