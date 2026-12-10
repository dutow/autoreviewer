require 'set'
require_relative 'client'

module HackorumPublish
  class LookupError < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code)
    end
  end

  module Patchsets
    MAX_PAGES = 50

    def self.lookup(client, topic_id:, version:)
      redirected = false
      params = {}
      seen = Set.new
      pages = 0
      loop do
        res = client.get("/topics/#{topic_id}/patchsets", params)
        pages += 1
        redirected ||= res.redirected
        data = res.body['data']
        data = [] unless data.is_a?(Array)
        hit = data.find { |p| p['number'] == version }
        return build(hit, topic_id, version, redirected) if hit

        cursor = res.body['next_cursor']
        numbers = data.map { |p| p['number'] }.compact
        break if cursor.nil? || (!numbers.empty? && numbers.all? { |n| n < version })
        raise LookupError.new('paging_loop') if pages >= MAX_PAGES || !seen.add?(cursor)

        params = { cursor: cursor }
      end
      raise LookupError.new('patchset_not_found')
    end

    def self.build(hit, topic_id, version, redirected)
      branch = hit['branch']
      if redirected && !(branch.is_a?(Hash) && branch['branch_name'] == "t#{topic_id}_#{version}")
        raise LookupError.new('merged_mismatch')
      end

      { rfc_message_id: hit['rfc_message_id'], branch_id: branch.is_a?(Hash) ? branch['id'] : nil }
    end

    def self.committed?(client, topic_id:, branch_id:)
      cf = client.get("/topics/#{topic_id}").body['commitfest']
      return true if cf.is_a?(Hash) && (cf['committed'] == true || cf['status'] == 'Committed')
      return false if branch_id.nil?

      client.get("/branches/#{branch_id}").body['state_reason'] == 'committed'
    end
  end
end
