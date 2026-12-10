require 'time'
require_relative 'client'
require_relative 'payload'
require_relative 'state'

module HackorumPublish
  class Sweep
    def initialize(project:, project_dir_name:, tree:, publisher:, state:, log:, now: -> { Time.now })
      @project = project
      @dir = project_dir_name
      @tree = tree
      @publisher = publisher
      @state = state
      @log = log
      @now = now
    end

    def run
      latest = @tree.latest_versions(@dir)
      cur = @state.get(@project)
      return baseline(latest) unless cur['since']

      since = Time.parse(cur['since'])
      trees = cur['trees'] || {}
      seen = {}
      begin
        latest.sort.each do |topic, v|
          next if trees[topic] == v[:tree]

          outcome = begin
            evaluate(topic, v[:version], since)
          rescue Error => e
            raise if e.auth?

            fail_topic(topic, v[:version], e)
          rescue StandardError => e
            fail_topic(topic, v[:version], e)
          end
          if outcome == :retry
            @log.call("WARNING: #{@project}: hackorum unreachable, sweep stopped")
            break
          end
          seen[topic] = v[:tree] unless outcome == :crashed
        end
      rescue Error => e
        raise unless e.auth?

        @log.call("WARNING: #{@project}: hackorum auth error (#{e.message}), sweep stopped")
      ensure
        record(seen)
      end
      nil
    end

    private

    def baseline(latest)
      at = @now.call.utc.iso8601
      @state.update(@project) do |h|
        next if h['since']

        h['since'] = at
        h['trees'] = (h['trees'] || {}).merge(latest.transform_values { |v| v[:tree] })
      end
      @log.call("#{@project}: hackorum publish baseline at #{at} (#{latest.size} topics, none sent)")
      nil
    end

    def evaluate(topic, version, since)
      read = @tree.reader(@dir, topic, version)
      reviewed = Payload.reviewed_at(read: read)
      return skip(topic, version, 'no reviewed_at') unless reviewed

      pub = @state.get(@project).dig('published', topic)
      return :old unless reviewed >= since || pub

      marked = Payload.finished?(read: read, marker: true)
      legacy = !marked && pub.is_a?(Hash) && pub['version'] == version && pub['marker'] == false &&
               !Payload.marker_run?(read: read)
      return skip(topic, version, 'not finished') unless marked || (legacy && Payload.finished?(read: read, marker: false))

      @publisher.publish(topic, version, read, marker: !legacy)
    end

    def fail_topic(topic, version, err)
      @log.call("WARNING: #{@project} #{topic} v#{version}: #{err.class}: #{err.message}")
      :crashed
    end

    def skip(topic, version, why)
      @log.call("#{@project} #{topic} v#{version}: #{why}, skipped")
      :skipped
    end

    def record(seen)
      return if seen.empty?

      @state.update(@project) { |h| (h['trees'] ||= {}).merge!(seen) }
    end
  end
end
