require 'fiddle'

module ReviewRun
  # processes below a pid, detached ones included once this process is their subreaper
  module ProcTree
    PR_SET_CHILD_SUBREAPER = 36

    module_function

    # orphans of our descendants reparent to us, not init
    def subreaper!
      prctl = Fiddle::Function.new(Fiddle.dlopen(nil)['prctl'], [Fiddle::TYPE_INT] * 5, Fiddle::TYPE_INT)
      prctl.call(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0).zero?
    rescue StandardError, Fiddle::DLError
      false
    end

    # live (non-zombie) descendants of root
    def descendants(root = Process.pid)
      kids = Hash.new { |h, k| h[k] = [] }
      Dir.glob('/proc/[0-9]*/stat').each do |f|
        state, ppid = File.read(f).rpartition(') ').last.split(' ', 3)
        kids[ppid.to_i] << File.basename(File.dirname(f)).to_i unless state == 'Z'
      rescue SystemCallError
        next
      end
      found = []
      todo = [root]
      while (pid = todo.shift)
        kids[pid].each do |k|
          next if k == Process.pid || found.include?(k)

          found << k
          todo << k
        end
      end
      found
    end

    # TERM, then KILL after grace; -> pids signalled
    def kill_descendants(root = Process.pid, grace: 15)
      pids = descendants(root)
      return [] if pids.empty?

      signal(pids, 'TERM')
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + grace
      until (left = pids & descendants(root)).empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep 0.1
      end
      signal(left, 'KILL')
      pids | descendants(root).tap { |late| signal(late, 'KILL') }
    end

    # reap exited children; only safe when no other code waits on a child
    def reap
      n = 0
      n += 1 while Process.wait(-1, Process::WNOHANG)
      n
    rescue Errno::ECHILD
      n
    end

    def signal(pids, sig)
      pids.each do |pid|
        Process.kill(sig, pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end
end
