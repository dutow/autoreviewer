module HackorumPublish
  module Verdict
    DESIGN = {
      'CHECKED_NO_OBJECTION' => ['Design OK', 'green'],
      'OPEN_QUESTIONS' => ['Open questions', 'gray'],
      'SIMPLER_DESIGN_EXISTS' => ['Simpler design exists', 'orange'],
      'MECHANISM_DOUBT' => ['Mechanism doubt', 'red']
    }.freeze

    READINESS = [
      [/\Aready for commit/i, 'ready for commit', 'green'],
      [/\Aclose to commit/i, 'close to commit', 'green'],
      [/\Aneeds work/i, 'needs work', 'orange'],
      [/\A(no\b[^.;:]*\bdefects?\b|code is fine)/i, 'no defects found', 'green']
    ].freeze

    RANK = %w[green gray orange red].freeze

    def self.from(summary_text, findings_json)
      summary = summary_text.to_s
      design = DESIGN[summary[/^\*\*Design verdict:\*\*[ \t]*([A-Z_]+)/, 1]]
      readiness = readiness(summary[/^\*\*Readiness:\*\*[ \t]*(.*)$/, 1], findings_json)
      parts = [design, readiness].compact
      return [nil, nil] if parts.empty?

      [parts.map(&:first).join('; '), parts.map(&:last).max_by { |c| RANK.index(c) }]
    end

    def self.readiness(text, findings_json)
      return nil if text.nil?

      text = text.strip
      READINESS.each do |re, label, color|
        return [label, color] if text =~ re
      end
      return ['needs work', 'orange'] if open_post?(findings_json)

      nil
    end

    def self.open_post?(findings_json)
      return false unless findings_json.is_a?(Hash) && findings_json['format'] == 2

      Array(findings_json['findings']).any? do |f|
        f['state'] == 'open' && %w[POST POST-MINOR].include?(f['post'])
      end
    end
  end
end
