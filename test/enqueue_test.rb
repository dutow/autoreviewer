require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'

class EnqueueTest < Minitest::Test
  BIN = File.expand_path('../bin/enqueue', __dir__)

  def setup
    @dir = Dir.mktmpdir
    @ws = File.join(@dir, 'ws')
    @state = File.join(@dir, 'state')
    FileUtils.mkdir_p(File.join(@ws, 'p'))
    File.write(File.join(@ws, 'p', 'project.yaml'), "name: p\n")
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def enqueue(*args)
    env = { 'WORKSPACE_DIR' => @ws, 'STATE_DIR' => @state, 'DEFAULT_PROJECT' => nil, 'REVIEW_QUEUE_FILE' => nil }
    Open3.capture2e(env, BIN, *args)
  end

  def queue_lines
    File.exist?(File.join(@state, 'queue')) ? File.read(File.join(@state, 'queue')).lines.map(&:chomp) : []
  end

  def test_force_marks_lines
    _out, st = enqueue('--force', 'p', '123', 't5')
    assert st.success?
    assert_equal ['p t123 force', 'p t5 force'], queue_lines
  end

  def test_without_force_unchanged
    _out, st = enqueue('p', 't5')
    assert st.success?
    assert_equal ['p t5'], queue_lines
  end

  def test_force_rejected_for_commits
    out, st = enqueue('--force', 'p', 'commits', 'a1b2c3d..e4f5a6b')
    refute st.success?
    assert_match(/apply to topics/, out)
    assert_empty queue_lines
  end

  def test_force_alone_is_usage_error
    out, st = enqueue('--force')
    refute st.success?
    assert_match(/Usage: enqueue/, out)
  end

  def force_topics
    f = File.join(@state, 'force_topics')
    File.exist?(f) ? File.read(f).lines.map(&:chomp) : []
  end

  def test_force_always_marks_and_lists
    _out, st = enqueue('--force-always', 'p', '123')
    assert st.success?
    assert_equal ['p t123 force'], queue_lines
    assert_equal ['p t123'], force_topics
    enqueue('--force-always', 'p', 't123')
    assert_equal ['p t123'], force_topics
  end

  def test_unforce_removes_without_queueing
    enqueue('--force-always', 'p', 't1', 't2')
    out, st = enqueue('--unforce', 'p', 't1', 't9')
    assert st.success?
    assert_equal ['p t2'], force_topics
    assert_equal ['p t1 force', 'p t2 force'], queue_lines
    assert_match(/Unforced: p t1/, out)
    assert_match(/Not forced: p t9/, out)
  end

  def test_unforce_with_force_rejected
    out, st = enqueue('--unforce', '--force', 'p', 't1')
    refute st.success?
    assert_match(/does not mix/, out)
  end

  def test_force_always_rejected_for_commits
    out, st = enqueue('--force-always', 'p', 'commits', 'a1b2c3d..e4f5a6b')
    refute st.success?
    assert_empty force_topics
    assert_empty queue_lines
    assert_match(/apply to topics/, out)
  end
end
