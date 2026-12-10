require 'minitest/autorun'
require 'tmpdir'
require 'time'
require_relative '../../lib/hackorum_publish'

class PublisherTest < Minitest::Test
  FIX = File.expand_path('../fixtures/hackorum_publish', __dir__)
  NOW = Time.utc(2026, 12, 11, 12, 0, 0)

  class FakeClient
    attr_reader :puts, :gets
    attr_accessor :put_error, :patchsets

    def initialize
      @puts = []
      @gets = 0
      @patchsets = [{ 'number' => 1, 'rfc_message_id' => 'rfc1@x', 'branch' => { 'id' => 9 } },
                    { 'number' => 2, 'rfc_message_id' => 'rfc2@x', 'branch' => { 'id' => 10 } }]
    end

    def get(_path, _params = {})
      @gets += 1
      raise @get_error if @get_error

      HackorumPublish::Client::Response.new({ 'data' => @patchsets }, false)
    end

    def get_error=(e)
      @get_error = e
    end

    def put_review(payload)
      @puts << payload
      raise @put_error if @put_error

      200
    end
  end

  def setup
    @dir = Dir.mktmpdir('hp-pub')
    @state = HackorumPublish::State.new(File.join(@dir, 's.json'))
    @client = FakeClient.new
    @logs = []
    @read = fixture('format2')
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def fixture(name, tweak: nil)
    lambda do |rel|
      f = File.join(FIX, name, rel)
      next nil unless File.exist?(f)

      s = File.read(f)
      tweak ? tweak.call(rel, s) : s
    end
  end

  def changed
    fixture('format2', tweak: ->(rel, s) { rel == 'findings.json' ? s.sub('"title": "', '"title": "Changed ') : s })
  end

  def pub(apply: true)
    HackorumPublish::Publisher.new(project: 'postgres', site_url: 'https://s', client: @client,
                                   state: @state, log: ->(m) { @logs << m }, now: -> { NOW },
                                   apply: apply)
  end

  def run_pub(topic = 't1', version = 1, read = @read, marker: true, **kw)
    pub(**kw).publish(topic, version, read, marker: marker)
  end

  def st
    @state.get('postgres')
  end

  def test_sends_and_records_hash
    assert_equal :sent, run_pub
    assert_equal 1, @client.puts.size
    assert_equal 'rfc1@x', @client.puts[0]['rfc_message_id']
    pubd = st['published']['t1']
    assert_equal 1, pubd['version']
    assert_equal true, pubd['marker']
    assert_equal 200, pubd['status']
    assert_equal NOW.iso8601, pubd['at']
    assert_equal 64, pubd['hash'].length
    assert_equal 'rfc1@x', st['patchsets']['t1']['1']
    assert_match(/\Apostgres t1 v1: sent/, @logs.last)
  end

  def test_unchanged_payload_makes_no_calls
    run_pub
    gets = @client.gets
    assert_equal :unchanged, run_pub
    assert_equal 1, @client.puts.size
    assert_equal gets, @client.gets
  end

  def test_changed_payload_resends_using_cached_rfc
    run_pub
    gets = @client.gets
    assert_equal :sent, run_pub('t1', 1, changed)
    assert_equal 2, @client.puts.size
    assert_equal gets, @client.gets
  end

  def test_new_version_resends
    run_pub
    assert_equal :sent, run_pub('t1', 2)
    assert_equal 'rfc2@x', @client.puts.last['rfc_message_id']
    assert_equal 2, st['published']['t1']['version']
  end

  def test_transient_error_leaves_state
    [500, 0, 429].each do |status|
      @client.put_error = HackorumPublish::Error.new(status)
      assert_equal :retry, run_pub
      assert_equal ['patchsets'], st.keys
      assert_equal({ 't1' => { '1' => 'rfc1@x' } }, st['patchsets'])
      FileUtils.rm_f(File.join(@dir, 's.json'))
    end
  end

  def test_unchanged_updates_marker
    run_pub('t1', 1, @read, marker: false)
    assert_equal false, st['published']['t1']['marker']
    assert_equal :unchanged, run_pub('t1', 1, @read, marker: true)
    assert_equal true, st['published']['t1']['marker']
    assert_equal 1, @client.puts.size
  end

  def test_unchanged_dry_run_keeps_marker
    run_pub('t1', 1, @read, marker: false)
    assert_equal :unchanged, run_pub('t1', 1, @read, marker: true, apply: false)
    assert_equal false, st['published']['t1']['marker']
  end

  def test_transient_lookup_error_retries
    @client.get_error = HackorumPublish::Error.new(503)
    assert_equal :retry, run_pub
    assert_equal({}, st)
  end

  def test_permanent_error_recorded_not_retried_until_hash_changes
    @client.put_error = HackorumPublish::Error.new(422, 'unknown_category')
    assert_equal :failed, run_pub
    err = st['errors']['t1']
    assert_equal 'unknown_category', err['code']
    assert_equal 422, err['status']
    assert_equal 1, err['version']
    assert_equal 1, @client.puts.size
    assert_equal :skipped_error, run_pub
    assert_equal 1, @client.puts.size
    assert_equal :failed, run_pub('t1', 1, changed)
    assert_equal 2, @client.puts.size
  end

  def test_hidden_by_admin_recorded
    @client.put_error = HackorumPublish::Error.new(409, 'hidden_by_admin')
    assert_equal :failed, run_pub
    assert_equal 'hidden_by_admin', st['errors']['t1']['code']
  end

  def test_lookup_error_recorded
    @client.patchsets = [{ 'number' => 1, 'rfc_message_id' => 'r', 'branch' => { 'id' => 1, 'branch_name' => 'other' } }]
    def @client.get(_p, _q = {})
      HackorumPublish::Client::Response.new({ 'data' => @patchsets }, true)
    end
    assert_equal :failed, run_pub
    assert_equal 'merged_mismatch', st['errors']['t1']['code']
    assert_empty @client.puts
  end

  def test_patchset_not_found_recorded
    @client.patchsets = []
    assert_equal :failed, run_pub
    assert_equal 'patchset_not_found', st['errors']['t1']['code']
  end

  def test_success_clears_error
    @client.put_error = HackorumPublish::Error.new(422, 'x')
    run_pub
    @client.put_error = nil
    assert_equal :sent, run_pub('t1', 1, changed)
    assert_nil st['errors']['t1']
  end

  def test_auth_error_raises
    @client.put_error = HackorumPublish::Error.new(403, 'reviewer_disabled')
    assert_raises(HackorumPublish::Error) { run_pub }
    assert_nil st['errors']
  end

  def test_no_payload
    assert_equal :no_payload, run_pub('t1', 1, ->(_r) { nil })
    assert_empty @client.puts
  end

  def test_dry_run_no_put_no_state
    assert_equal :dry_run, run_pub(apply: false)
    assert_empty @client.puts
    assert_equal({}, st)
    assert_match(/dry_run/, @logs.last)
    @client.patchsets = []
    assert_equal :failed, run_pub(apply: false)
    assert_equal({}, st)
  end
end
