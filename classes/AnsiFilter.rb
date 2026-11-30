# frozen_string_literal: true

# AnsiFilter
#
# Heuristic detection, sanitization, and burst classification for ANSI/ASCII art
# and mIRC formatting in IRC chat traffic.
#
# @author [0] Core Team
module AnsiFilter
  # Unicode Block Elements (U+2580..U+259F) and Box Drawing (U+2500..U+257F),
  # plus Geometric Shapes (U+25A0..U+25FF).
  BLOCK_CHARS = /[\u2500-\u259F\u25A0-\u25FF]/

  # mIRC color codes: \x03[FG][,BG]
  MIRC_COLOR  = /\x03(?:\d{1,2}(?:,\d{1,2})?)?/

  # IRC control bytes: bold (\x02), reset (\x0F), reverse (\x16), italic (\x1D), underline (\x1F)
  MIRC_CTRL   = /[\x02\x0F\x16\x1D\x1F]/

  # Repeated punctuation / drawing symbols (e.g. "----------", "======", "//////", ".......")
  REPEATED_SYM = /([^\w\s])\1{4,}/

  module_function

  # Strips mIRC color codes, formatting bytes, and non-printable control characters.
  #
  # @param text [String, nil]
  # @return [String] Plain text stripped of IRC formatting
  def strip_irc(text)
    text.to_s
        .gsub(MIRC_COLOR, '')
        .gsub(MIRC_CTRL, '')
        .gsub(/[\x00-\x1F\x7F]/, '')
  end

  # Checks whether a single line constitutes an ANSI art line, divider bar,
  # or high-density formatting dump.
  #
  # @param text [String, nil] Raw text line
  # @return [Boolean] true if line is candidate ANSI/ASCII art
  def single_line_art?(text)
    s = text.to_s
    return false if s.empty?

    # 1. Block character count
    block_count = s.scan(BLOCK_CHARS).length
    return true if block_count >= 3

    # 2. Dense color codes
    color_count = s.scan(MIRC_COLOR).length
    return true if color_count >= 4

    clean = strip_irc(s).strip
    return false if clean.empty?

    # 3. Repeated symbol divider lines (e.g. "────────────────────", "==========", "----------")
    if clean.match?(REPEATED_SYM)
      alpha_count = clean.scan(/[a-zA-Z0-9]/).length
      return true if alpha_count < 4
    end

    # 4. Low alphanumeric density on lines of non-trivial length
    if clean.length >= 10
      alpha = clean.scan(/[a-zA-Z0-9]/).length
      return true if (alpha.to_f / clean.length) < 0.20
    end

    false
  end

  # Evaluates whether a sequence of lines (a burst from the same user)
  # constitutes an ANSI/ASCII art block.
  #
  # @param lines [Array<String>] Sequence of raw message lines
  # @return [Array(Boolean, String, Float)] [is_art, reason, confidence]
  def classify_burst(lines)
    return [false, "empty", 0.0] if lines.nil? || lines.empty?

    if lines.length == 1
      is_art = single_line_art?(lines.first)
      return [is_art, is_art ? "single_line_art" : "normal_text", is_art ? 1.0 : 0.0]
    end

    total_lines = lines.length
    block_count = 0
    color_count = 0
    art_line_count = 0
    empty_lines = 0
    total_chars = 0
    total_alpha = 0

    lines.each do |line|
      s = line.to_s
      clean = strip_irc(s).strip
      if clean.empty?
        empty_lines += 1
        next
      end

      blocks = s.scan(BLOCK_CHARS).length
      colors = s.scan(MIRC_COLOR).length
      block_count += blocks
      color_count += colors

      alpha = clean.scan(/[a-zA-Z0-9]/).length
      total_chars += clean.length
      total_alpha += alpha

      art_line_count += 1 if single_line_art?(s)
    end

    non_empty = total_lines - empty_lines
    return [false, "all_empty", 0.0] if non_empty == 0

    art_ratio = art_line_count.to_f / non_empty
    avg_blocks = block_count.to_f / non_empty
    avg_colors = color_count.to_f / non_empty
    overall_alpha_ratio = total_chars > 0 ? (total_alpha.to_f / total_chars) : 1.0

    # Rule 1: High block drawing character concentration
    if avg_blocks >= 1.5 || block_count >= 8
      return [true, "block_art", 0.95]
    end

    # Rule 2: High color code concentration (e.g. rainbow art floods)
    if avg_colors >= 2.0 || color_count >= 16
      return [true, "color_art", 0.95]
    end

    # Rule 3: Significant proportion of individual art lines in a multi-line burst
    if total_lines >= 3 && art_ratio >= 0.50
      return [true, "mixed_art", 0.90]
    end

    # Rule 4: Low overall alphanumeric ratio (ASCII art diagrams/figures)
    if total_lines >= 3 && overall_alpha_ratio < 0.25
      return [true, "ascii_art", 0.85]
    end

    # Rule 5: 2-line burst with high art concentration
    if total_lines == 2 && (art_line_count == 2 || avg_blocks >= 2.0 || avg_colors >= 4.0)
      return [true, "dense_art_pair", 0.80]
    end

    [false, "normal_text", 0.0]
  end
end
