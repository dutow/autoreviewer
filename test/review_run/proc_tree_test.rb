require 'minitest/autorun'
require 'open3'

require_relative '../../lib/review_run/proc_tree'

class ProcTreeTest < Minitest::Test
  def alive?(pid)
    Process.kill(0, pid)
    !File.read("/proc/#{pid}/stat").split(') ').last.start_with?('Z')
  rescue Errno::ESRCH, Errno::ENOENT
    false
  end

  def test_descendants_and_kill
    r, w = IO.pipe
    pid = Process.spawn('bash', '-c', 'sleep 300 & echo $!; wait', out: w)
    w.close
    child = r.gets.to_i
    r.close
    found = ReviewRun::ProcTree.descendants
    assert_includes found, pid
    assert_includes found, child
    killed = ReviewRun::ProcTree.kill_descendants(grace: 2)
    assert_includes killed, pid
    assert_includes killed, child
    refute alive?(pid)
    refute alive?(child)
  end

  def test_orphan_reparented_and_killed
    assert ReviewRun::ProcTree.subreaper!
    out, st = Open3.capture2('bash', '-c', 'setsid sleep 300 >/dev/null 2>&1 & echo $!')
    assert st.success?
    orphan = out.to_i
    assert_includes ReviewRun::ProcTree.descendants, orphan
    assert_includes ReviewRun::ProcTree.kill_descendants(grace: 2), orphan
    refute alive?(orphan)
  end

  def test_none
    assert_equal [], ReviewRun::ProcTree.kill_descendants(grace: 1)
  end
end
