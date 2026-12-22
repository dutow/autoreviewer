require 'fileutils'

module ReviewRun
  # Topics reviewed regardless of size, one "<project> <topic>" per line.
  class ForceTopics
    def self.for(state_dir)
      new(File.join(state_dir, 'force_topics'))
    end

    def initialize(path)
      @path = path
    end

    def entries
      return [] unless File.exist?(@path)

      File.readlines(@path, chomp: true).map(&:split).select { |e| e.size == 2 }
    end

    def include?(project, topic)
      entries.include?([project, topic])
    end

    def add(project, topic)
      return if include?(project, topic)

      FileUtils.mkdir_p(File.dirname(@path))
      File.open(@path, 'a') { |f| f.puts("#{project} #{topic}") }
    end

    def remove(project, topic)
      return false unless include?(project, topic)

      keep = entries.reject { |e| e == [project, topic] }
      File.write(@path, keep.map { |e| "#{e.join(' ')}\n" }.join)
      true
    end
  end
end
