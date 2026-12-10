require 'minitest/autorun'
require 'json'
require 'open3'
require 'time'
require 'tmpdir'
require_relative '../../lib/hackorum_publish'

class BackfillTest < Minitest::Test
  FIX = File.expand_path('../fixtures/hackorum_publish/format2', __dir__)
  BIN = File.expand_path('../../bin/hackorum-backfill', __dir__)
  NOW = Time.utc(2026, 12, 11, 12, 0, 0)

  class FakeTree
    def initialize
      @files = {}
    end

    def add(topic, version, reviewed_at: NOW - 3600, completed: true, summary: true)
      meta = JSON.parse(File.read(File.join(FIX, 'metadata.json')))
      meta['reviewed_at'] = reviewed_at&.utc&.iso8601
      meta['completed_at'] = NOW.utc.iso8601 if completed
      files = { 'metadata.json' => JSON.generate(meta), 'findings.json' => File.read(File.join(FIX, 'findings.json')) }
      files['05-summary.md'] = File.read(File.join(FIX, '05-summary.md')) if summary
      @files[[topic, version]] = files
    end

    def all_versions(_dir)
      @files.keys.group_by(&:first).transform_values { |l| l.map(&:last).sort.reverse }
    end

    def reader(_dir, topic, version)
      files = @files.fetch([topic, version])
      ->(rel) { files[rel] }
    end
  end

  class FakeClient
    attr_reader :puts, :gets
    attr_accessor :topic_body, :branch_body, :get_error

    def initialize
      @puts = []
      @gets = []
      @topic_body = {}
      @branch_body = {}
    end

    def get(path, _params = {})
      @gets << path
      raise @get_error if @get_error

      body = case path
             when %r{/patchsets\z}
               n = path[%r{/topics/(\d+)}, 1].to_i
               { 'data' => (1..5).map { |v| { 'number' => v, 'rfc_message_id' => "rfc#{n}v#{v}@x", 'branch' => { 'id' => n * 10 + v } } } }
             when %r{/branches/} then @branch_body
             else @topic_body
             end
      HackorumPublish::Client::Response.new(body, false)
    end

    def put_review(payload)
      @puts << payload
      200
    end
  end

  def setup
    @dir = Dir.mktmpdir('hp-bf')
    @state = HackorumPublish::State.new(File.join(@dir, 's.json'))
    @tree = FakeTree.new
    @client = FakeClient.new
    @logs = []
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def backfill(apply: true)
    pub = HackorumPublish::Publisher.new(project: 'postgres', site_url: 'https://s', client: @client,
                                         state: @state, log: ->(m) { @logs << m }, now: -> { NOW }, apply: apply)
    HackorumPublish::Backfill.new(project: 'postgres', project_dir_name: 'postgres', tree: @tree, client: @client,
                                  publisher: pub, log: ->(m) { @logs << m }, now: -> { NOW })
  end

  def test_skips_old_reviews
    @tree.add('t1', 1, reviewed_at: NOW - 40 * 86_400)
    @tree.add('t2', 1, reviewed_at: NOW - 29 * 86_400)
    assert_equal({ old: 1, sent: 1 }, backfill.run(days: 30))
    assert_equal ['https://s/p/postgres/t/t2/v/1'], @client.puts.map { |p| p['url'] }
  end

  def test_picks_newest_finished_version
    @tree.add('t1', 2)
    @tree.add('t1', 3, completed: false, summary: false)
    assert_equal({ sent: 1 }, backfill.run(days: 30))
    assert_equal 'https://s/p/postgres/t/t1/v/2', @client.puts[0]['url']
  end

  def test_marker_less_finished_version_is_used
    @tree.add('t1', 1, completed: false)
    assert_equal({ sent: 1 }, backfill.run(days: 30))
  end

  def test_nothing_finished_is_skipped
    @tree.add('t1', 1, completed: false, summary: false)
    assert_equal({ unfinished: 1 }, backfill.run(days: 30))
  end

  def test_missing_reviewed_at_is_skipped
    @tree.add('t1', 1, reviewed_at: nil)
    assert_equal({ old: 1 }, backfill.run(days: 30))
    assert(@logs.any? { |l| l.include?('no reviewed_at') })
  end

  def test_skips_committed_topic
    @tree.add('t1', 1)
    @client.topic_body = { 'commitfest' => { 'committed' => true } }
    assert_equal({ committed: 1 }, backfill.run(days: 30))
    assert_empty @client.puts
  end

  def test_skips_committed_branch
    @tree.add('t1', 1)
    @client.branch_body = { 'state_reason' => 'committed' }
    assert_equal({ committed: 1 }, backfill.run(days: 30))
  end

  def test_partial_commits_not_skipped
    @tree.add('t1', 1)
    @client.topic_body = { 'commit_count' => 2, 'commitfest' => { 'committed' => false, 'status' => 'Needs review' } }
    @client.branch_body = { 'state_reason' => nil }
    assert_equal({ sent: 1 }, backfill.run(days: 30))
  end

  def test_dry_run_sends_nothing
    @tree.add('t1', 1)
    assert_equal({ dry_run: 1 }, backfill(apply: false).run(days: 30))
    assert_empty @client.puts
    assert_equal({}, @state.get('postgres'))
    assert(@logs.any? { |l| l.include?('dry_run') && l.include?('https://s/p/postgres/t/t1/v/1') })
  end

  def test_rerun_is_idempotent
    @tree.add('t1', 1)
    @tree.add('t2', 1)
    assert_equal({ sent: 2 }, backfill.run(days: 30))
    assert_equal({ unchanged: 2 }, backfill.run(days: 30))
    assert_equal 2, @client.puts.size
  end

  def test_lookup_error_is_skipped
    @tree.add('t1', 6)
    assert_equal({ failed: 1 }, backfill.run(days: 30))
    assert(@logs.any? { |l| l.include?('patchset_not_found') })
  end

  def test_transient_error_counts_retry_and_continues
    @tree.add('t1', 1)
    @tree.add('t2', 1)
    @client.get_error = HackorumPublish::Error.new(503)
    assert_equal({ retry: 2 }, backfill.run(days: 30))
  end

  def test_auth_error_stops
    @tree.add('t1', 1)
    @tree.add('t2', 1)
    @client.get_error = HackorumPublish::Error.new(401)
    counts = backfill.run(days: 30)
    assert_equal({ auth_error: 1 }, counts)
    assert_equal 1, @client.gets.size
  end

  def test_cli_aborts_when_not_enabled
    Dir.mkdir(File.join(@dir, 'postgres'))
    File.write(File.join(@dir, 'postgres', 'project.yaml'), "name: postgres\n")
    out, st = Open3.capture2e({ 'WORKSPACE_DIR' => @dir }, BIN, 'postgres')
    refute st.success?
    assert_match(/hackorum_publish.*not enabled/, out)
  end

  def test_cli_aborts_on_unknown_project
    out, st = Open3.capture2e({ 'WORKSPACE_DIR' => @dir }, BIN, 'nope')
    refute st.success?
    assert_match(/no project/, out)
  end
end
