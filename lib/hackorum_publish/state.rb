require 'json'
require 'fileutils'

module HackorumPublish
  class State
    def initialize(path)
      @path = path
    end

    def get(project)
      deep_copy(read[project] || {})
    end

    def update(project)
      FileUtils.mkdir_p(File.dirname(@path))
      File.open("#{@path}.lock", File::RDWR | File::CREAT, 0o644) do |lock|
        lock.flock(File::LOCK_EX)
        data = read
        h = data[project] || {}
        yield h
        data[project] = h
        write(data)
      end
    end

    private

    def read
      return {} unless File.exist?(@path)
      data = JSON.parse(File.read(@path))
      raise 'not an object' unless data.is_a?(Hash)
      data
    rescue JSON::ParserError, RuntimeError => e
      warn "hackorum-publish: state file unreadable (#{e.message}), starting empty"
      {}
    end

    def write(data)
      tmp = "#{@path}.tmp.#{Process.pid}"
      File.write(tmp, JSON.pretty_generate(data) + "\n")
      File.rename(tmp, @path)
    end

    def deep_copy(obj)
      JSON.parse(JSON.generate(obj))
    end
  end
end
