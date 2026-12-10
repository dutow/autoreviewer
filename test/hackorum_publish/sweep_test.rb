require 'minitest/autorun'
require 'json'
require 'time'
require_relative 'git_helper'
require_relative '../../lib/hackorum_publish'

class SweepTest < Minitest::Test
  include GitHelper

  FIX = File.expand_path('../fixtures/hackorum_publish/format2', __dir__)
  NOW = Time.utc(2026, 12, 11, 12, 0, 0)
  SINCE = Time.utc(2026, 12, 11, 0, 0, 0)

  class FakePublisher
    attr_reader :calls
    attr_accessor :outcomes

    def initialize
      @calls = []
      @outcomes = {}
    end

    def publish(topic, version, read, marker:)
      @calls << [topic, version, marker]
      read.call('findings.json')
      out = @outcomes.fetch(topic, :sent)
      raise out if out.is_a?(Exception)

      out
    end
  end

  def setup
    setup_git_repo
    @state = HackorumPublish::State.new(File.join(@git_tmp, 'hp.state'))
    @pub = FakePublisher.new
    @logs = []
  end

  def teardown
    teardown_git_repo
  end

  def add_review(topic, version, reviewed_at: NOW - 3600, completed: true, summary: true, started: false)
    meta = JSON.parse(File.read(File.join(FIX, 'metadata.json')))
    meta['topic'] = topic
    meta['version'] = version
    meta['reviewed_at'] = reviewed_at&.utc&.iso8601
    meta['started_at'] = (NOW - 120).utc.iso8601 if started
    meta['completed_at'] = (NOW - 60).utc.iso8601 if completed
    write_review_file('postgres', topic, version, 'metadata.json', JSON.generate(meta))
    write_review_file('postgres', topic, version, 'findings.json', File.read(File.join(FIX, 'findings.json')))
    write_review_file('postgres', topic, version, '05-summary.md', File.read(File.join(FIX, '05-summary.md'))) if summary
  end

  def push(msg = 'c')
    commit_all(msg)
    push_repo
  end

  def tree
    HackorumPublish::GitTree.new(repo: @repo, ref: HackorumPublish::GitTree.upstream(@repo))
  end

  def sweep(t = tree)
    HackorumPublish::Sweep.new(project: 'postgres', project_dir_name: 'postgres', tree: t,
                               publisher: @pub, state: @state, log: ->(m) { @logs << m },
                               now: -> { NOW }).run
  end

  def st
    @state.get('postgres')
  end

  def seed(extra = {})
    @state.update('postgres') do |h|
      h['since'] = SINCE.iso8601
      extra.each { |k, v| h[k] = v }
    end
  end

  def pushed_trees
    tree.latest_versions('postgres').transform_values { |v| v[:tree] }
  end

  def test_baseline_publishes_nothing
    add_review('t1', 1)
    add_review('t2', 3)
    add_review('t3', 2, completed: false)
    push
    assert_nil sweep
    assert_empty @pub.calls
    assert_equal NOW.iso8601, st['since']
    assert_equal %w[t1 t2 t3], st['trees'].keys.sort
    assert_equal pushed_trees, st['trees']
    assert(@logs.any? { |l| l.include?('baseline') })
  end

  def test_new_finished_review_published
    seed
    add_review('t1', 2)
    push
    sweep
    assert_equal [['t1', 2, true]], @pub.calls
    assert_equal pushed_trees, st['trees']
  end

  def test_unfinished_not_published
    seed
    add_review('t1', 1, completed: false)
    push
    sweep
    assert_empty @pub.calls
    assert_equal pushed_trees, st['trees']
  end

  def test_unpushed_not_published
    seed
    add_review('t1', 1)
    commit_all
    sweep
    assert_empty @pub.calls
    assert_nil st['trees']
  end

  def test_pre_since_topic_ignored
    seed
    add_review('t1', 1, reviewed_at: SINCE - 86_400)
    push
    sweep
    assert_empty @pub.calls
    assert_equal pushed_trees, st['trees']
  end

  def test_missing_reviewed_at_skipped
    seed('published' => { 't1' => { 'version' => 1, 'hash' => 'h', 'marker' => true } })
    add_review('t1', 1, reviewed_at: nil)
    push
    sweep
    assert_empty @pub.calls
    assert_equal 1, @logs.grep(/t1 v1.*reviewed_at/).size
  end

  def test_published_legacy_topic_resynced
    seed('published' => { 't1' => { 'version' => 1, 'hash' => 'h', 'marker' => false } },
         'trees' => { 't1' => 'old' })
    add_review('t1', 1, reviewed_at: SINCE - 86_400, completed: false)
    push
    sweep
    assert_equal [['t1', 1, false]], @pub.calls
  end

  def test_legacy_rule_skips_started_run
    seed('published' => { 't1' => { 'version' => 1, 'hash' => 'h', 'marker' => false } },
         'trees' => { 't1' => 'old' })
    add_review('t1', 1, reviewed_at: SINCE - 86_400, completed: false, started: true)
    push
    sweep
    assert_empty @pub.calls
    assert(@logs.any? { |l| l.include?('t1 v1: not finished') })
  end

  def test_legacy_rule_needs_same_version
    seed('published' => { 't1' => { 'version' => 1, 'hash' => 'h', 'marker' => false } })
    add_review('t1', 2, completed: false)
    push
    sweep
    assert_empty @pub.calls
  end

  def test_marked_version_of_legacy_topic_records_marker
    seed('published' => { 't1' => { 'version' => 1, 'hash' => 'h', 'marker' => false } })
    add_review('t1', 1)
    push
    sweep
    assert_equal [['t1', 1, true]], @pub.calls
  end

  def test_rerun_of_marker_version_skipped
    seed('published' => { 't1' => { 'version' => 5, 'hash' => 'h', 'marker' => true } },
         'trees' => { 't1' => 'old' })
    add_review('t1', 5, completed: false)
    push
    sweep
    assert_empty @pub.calls
  end

  def test_unchanged_tree_not_read
    seed
    add_review('t1', 1)
    push
    sweep
    assert_equal 1, @pub.calls.size
    t = tree
    def t.reader(*)
      raise 'read unchanged tree'
    end
    sweep(t)
    assert_equal 1, @pub.calls.size
  end

  def test_retry_stops_sweep
    seed('trees' => { 't3' => 'old3' })
    add_review('t1', 1)
    add_review('t2', 1)
    add_review('t3', 1)
    push
    @pub.outcomes['t2'] = :retry
    sweep
    assert_equal [['t1', 1, true], ['t2', 1, true]], @pub.calls
    assert_equal({ 't1' => pushed_trees['t1'], 't3' => 'old3' }, st['trees'])
    assert_equal 1, @logs.grep(/WARNING: postgres: hackorum unreachable, sweep stopped/).size
    @pub.outcomes.clear
    sweep
    assert_equal [['t1', 1, true], ['t2', 1, true], ['t2', 1, true], ['t3', 1, true]], @pub.calls
    assert_equal pushed_trees, st['trees']
  end

  def test_auth_error_stops_sweep
    seed('trees' => { 't3' => 'old3' })
    add_review('t1', 1)
    add_review('t2', 1)
    add_review('t3', 1)
    push
    @pub.outcomes['t2'] = HackorumPublish::Error.new(403, 'reviewer_disabled')
    sweep
    assert_equal [['t1', 1, true], ['t2', 1, true]], @pub.calls
    assert_equal({ 't1' => pushed_trees['t1'], 't3' => 'old3' }, st['trees'])
    assert(@logs.any? { |l| l.include?('reviewer_disabled') })
  end

  def test_topic_error_does_not_block_others
    seed
    add_review('t1', 1)
    add_review('t2', 1)
    push
    @pub.outcomes['t1'] = TypeError.new('boom')
    sweep
    assert_equal [['t1', 1, true], ['t2', 1, true]], @pub.calls
    assert_equal %w[t2], st['trees'].keys
    assert(@logs.any? { |l| l.include?('WARNING') && l.include?('t1 v1') && l.include?('boom') })
  end

  def test_unfinished_published_once_finished
    seed
    add_review('t1', 1, completed: false)
    push
    sweep
    assert_empty @pub.calls
    assert_equal pushed_trees, st['trees']
    add_review('t1', 1)
    push
    sweep
    assert_equal [['t1', 1, true]], @pub.calls
    assert_equal pushed_trees, st['trees']
  end
end
