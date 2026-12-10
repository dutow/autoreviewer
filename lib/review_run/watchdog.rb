require 'open3'

require_relative 'proc_tree'

module ReviewRun
  # kills a session's process tree past a wall-clock limit or when free disk drops below a floor
  class Watchdog
    attr_reader :reason

    def self.df_free_gb(path)
      out, st = Open3.capture2e('df', '-Pk', path)
      return nil unless st.success?

      kb = out.lines[1]&.split&.[](3)
      kb && Float(kb) / 1_048_576
    rescue StandardError
      nil
    end

    def initialize(timeout:, min_free_gb:, paths:, interval: 30, on_trip: -> { ProcTree.kill_descendants },
                   free_gb: self.class.method(:df_free_gb))
      @timeout = timeout
      @min_free_gb = min_free_gb
      @paths = paths
      @interval = interval
      @on_trip = on_trip
      @free_gb = free_gb
      @reason = nil
    end

    def start
      @started = now
      @stop = Queue.new
      @thread = Thread.new { watch }
      self
    end

    def stop
      @stop&.push(true)
      @thread&.join
      nil
    end

    private

    def watch
      loop do
        if (r = check)
          @reason = r
          @on_trip.call
          return
        end
        return if @stop.pop(timeout: @interval)
      end
    end

    def check
      return "timeout after #{num(@timeout)}s" if now - @started >= @timeout

      @paths.each do |p|
        free = @free_gb.call(p)
        return "disk free #{free.floor}GB < #{num(@min_free_gb)}GB on #{p}" if free && free < @min_free_gb
      end
      nil
    end

    def num(x) = x.to_s.delete_suffix('.0')

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
