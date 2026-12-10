require 'json'
require 'time'
require_relative 'verdict'

module HackorumPublish
  module Payload
    TEXT_MAX = 500
    FINDINGS_MAX = 300
    CATEGORIES = %w[bug likely_bug suspicious risky nitpick typo].freeze
    STATUS = {
      'open' => 'open',
      'fixed' => 'fixed',
      'withdrawn' => 'withdrawn',
      'dismissed' => 'withdrawn',
      'closed' => 'withdrawn'
    }.freeze

    def self.parse(read, path)
      raw = read.call(path)
      raw && JSON.parse(raw)
    rescue JSON::ParserError
      nil
    end

    def self.reviewed_at(read:)
      meta = parse(read, 'metadata.json')
      meta.is_a?(Hash) && meta['reviewed_at'] ? Time.parse(meta['reviewed_at']) : nil
    rescue ArgumentError, TypeError
      nil
    end

    def self.finished?(read:, marker:)
      if marker
        meta = parse(read, 'metadata.json')
        meta.is_a?(Hash) && !meta['completed_at'].to_s.empty?
      else
        !read.call('05-summary.md').nil? && !read.call('findings.json').nil?
      end
    end

    def self.build(read:, project:, topic:, version:, site_url:, now:)
      fj = parse(read, 'findings.json')
      return nil unless fj.is_a?(Hash)

      url = "#{site_url}/p/#{project}/t/#{topic}/v/#{version}"
      reviewed = [reviewed_at(read: read) || now, now].min
      text, color = Verdict.from(read.call('05-summary.md'), fj)
      out = {
        'url' => url,
        'reviewed_at' => reviewed.utc.iso8601,
        'counts' => counts(fj),
        'verdict' => text,
        'verdict_color' => color,
        'findings' => (findings(fj, url) if fj['format'] == 2)
      }
      out.compact
    end

    def self.counts(fj)
      (fj['severity'] || {}).to_h { |k, v| [k.to_s.downcase, v] }.slice(*CATEGORIES)
    end

    def self.findings(fj, url)
      list = Array(fj['findings']).select do |f|
        CATEGORIES.include?(f['severity'].to_s.downcase) && STATUS[f['state']] && !f['title'].to_s.strip.empty?
      end
      list = list.partition { |f| f['state'] == 'open' }.flatten(1)
      list.first(FINDINGS_MAX).map do |f|
        {
          'id' => f['id'],
          'category' => f['severity'].downcase,
          'text' => cut(f['title']),
          'url' => "#{url}/f/findings/#{f['id']}.md",
          'status' => STATUS[f['state']]
        }
      end
    end

    def self.cut(title)
      s = title.to_s.gsub(/\s+/, ' ').strip
      s.length > TEXT_MAX ? "#{s[0, TEXT_MAX - 3]}..." : s
    end
  end
end
