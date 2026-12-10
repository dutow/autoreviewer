require 'digest'
require 'json'
require 'time'
require_relative 'client'
require_relative 'patchsets'
require_relative 'payload'
require_relative 'state'

module HackorumPublish
  class Publisher
    def initialize(project:, site_url:, client:, state:, log:, now: -> { Time.now }, apply: true)
      @project = project
      @site_url = site_url
      @client = client
      @state = state
      @log = log
      @now = now
      @apply = apply
    end

    def publish(topic, version, read, marker:)
      payload = Payload.build(read: read, project: @project, topic: topic, version: version,
                              site_url: @site_url, now: @now.call)
      return done(topic, version, :no_payload) unless payload

      hash = Digest::SHA256.hexdigest(JSON.generate(payload))
      cur = @state.get(@project)
      if same?(cur.dig('published', topic), version, hash)
        sync_marker(topic, marker, cur) if @apply
        return done(topic, version, :unchanged)
      end
      return done(topic, version, :skipped_error) if same?(cur.dig('errors', topic), version, hash)

      rfc = cur.dig('patchsets', topic, version.to_s)
      rfc ||= lookup(topic, version)
      return done(topic, version, :dry_run, JSON.generate(payload)) unless @apply

      status = @client.put_review(payload.merge('rfc_message_id' => rfc))
      record_success(topic, version, hash, status, marker)
      done(topic, version, :sent, "http #{status}")
    rescue LookupError => e
      fail_permanent(topic, version, hash, e.code, nil)
    rescue Error => e
      raise if e.auth?
      return done(topic, version, :retry, "#{e.status} #{e.code}".strip) if e.transient?

      fail_permanent(topic, version, hash, e.code, e.status)
    end

    private

    def same?(entry, version, hash)
      entry.is_a?(Hash) && entry['version'] == version && entry['hash'] == hash
    end

    def lookup(topic, version)
      found = Patchsets.lookup(@client, topic_id: topic[1..].to_i, version: version)
      rfc = found[:rfc_message_id]
      @state.update(@project) { |h| ((h['patchsets'] ||= {})[topic] ||= {})[version.to_s] = rfc } if @apply
      rfc
    end

    def record_success(topic, version, hash, status, marker)
      at = @now.call.utc.iso8601
      @state.update(@project) do |h|
        (h['published'] ||= {})[topic] = { 'version' => version, 'hash' => hash, 'at' => at,
                                           'status' => status, 'marker' => marker }
        h['errors']&.delete(topic)
      end
    end

    def sync_marker(topic, marker, cur)
      return if cur.dig('published', topic, 'marker') == marker

      @state.update(@project) do |h|
        h['published'][topic]['marker'] = marker if h.dig('published', topic)
      end
    end

    def fail_permanent(topic, version, hash, code, status)
      at = @now.call.utc.iso8601
      if @apply
        @state.update(@project) do |h|
          (h['errors'] ||= {})[topic] = { 'version' => version, 'hash' => hash, 'code' => code,
                                          'status' => status, 'at' => at }
        end
      end
      done(topic, version, :failed, "#{status} #{code}".strip)
    end

    def done(topic, version, outcome, detail = nil)
      @log.call(["#{@project} #{topic} v#{version}: #{outcome}", detail].compact.join(' '))
      outcome
    end
  end
end
