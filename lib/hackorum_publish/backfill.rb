require_relative 'client'
require_relative 'patchsets'
require_relative 'payload'

module HackorumPublish
  class Backfill
    def initialize(project:, project_dir_name:, tree:, client:, publisher:, log:, now: -> { Time.now })
      @project = project
      @dir = project_dir_name
      @tree = tree
      @client = client
      @publisher = publisher
      @log = log
      @now = now
    end

    def run(days:)
      cutoff = @now.call - days * 86_400
      counts = Hash.new(0)
      @tree.all_versions(@dir).sort.each do |topic, versions|
        outcome = begin
          evaluate(topic, versions, cutoff)
        rescue Error => e
          if e.auth?
            @log.call("WARNING: #{@project}: hackorum auth error (#{e.message}), backfill stopped")
            counts[:auth_error] += 1
            break
          end
          fail_topic(topic, e, e.transient? ? :retry : :failed)
        rescue StandardError => e
          fail_topic(topic, e, :crashed)
        end
        counts[outcome] += 1
      end
      counts.to_h
    end

    private

    def evaluate(topic, versions, cutoff)
      version = versions.find { |v| Payload.finished?(read: @tree.reader(@dir, topic, v), marker: false) }
      return note(topic, nil, 'no finished version', :unfinished) unless version

      read = @tree.reader(@dir, topic, version)
      reviewed = Payload.reviewed_at(read: read)
      return note(topic, version, 'no reviewed_at, skipped', :old) unless reviewed
      return note(topic, version, "reviewed #{reviewed.utc.iso8601}, too old", :old) if reviewed < cutoff

      id = topic[1..].to_i
      found = Patchsets.lookup(@client, topic_id: id, version: version)
      return note(topic, version, 'committed, skipped', :committed) if Patchsets.committed?(@client, topic_id: id, branch_id: found[:branch_id])

      @publisher.publish(topic, version, read, marker: Payload.finished?(read: read, marker: true))
    rescue LookupError => e
      note(topic, version, "lookup #{e.code}, skipped", :failed)
    end

    def note(topic, version, why, outcome)
      @log.call("#{@project} #{topic}#{" v#{version}" if version}: #{why}")
      outcome
    end

    def fail_topic(topic, err, outcome)
      @log.call("WARNING: #{@project} #{topic}: #{err.class}: #{err.message}")
      outcome
    end
  end
end
