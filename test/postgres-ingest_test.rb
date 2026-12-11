require 'minitest/autorun'
require 'json'
require 'net/http'

load File.expand_path('../examples/workspace/postgres/ingest', __dir__)

class PostgresIngestTest < Minitest::Test
  def resp(klass, code, body = '', headers = {})
    r = klass.new('1.1', code.to_s, '')
    r.instance_variable_set(:@body, body)
    r.instance_variable_set(:@read, true)
    headers.each { |k, v| r[k] = v }
    r
  end

  def ok(data) = resp(Net::HTTPOK, 200, JSON.generate(data))

  def stub(responses)
    calls = []
    waits = []
    script = self
    Object.send(:define_method, :net_get) do |uri|
      calls << uri.to_s
      r = responses.shift
      script.flunk "unexpected request #{uri}" unless r
      raise r if r.is_a?(Exception)

      r
    end
    Object.send(:define_method, :pause) { |s| waits << s }
    [calls, waits]
  end

  def test_retries_transient_then_succeeds
    calls, waits = stub([resp(Net::HTTPServiceUnavailable, 503), Errno::ECONNRESET.new,
                         resp(Net::HTTPTooManyRequests, 429, '', 'retry-after' => '40'),
                         resp(Net::HTTPOK, 200, '<html>busy</html>'), ok('id' => 1)])
    _out, err = capture_io { assert_equal({ 'id' => 1 }, api_get('/topics/1')) }
    assert_equal 5, calls.size
    assert_equal [5, 15, 40, 60], waits
    assert_match(/HTTP 503, retry 1/, err)
  end

  def test_gives_up_after_all_retries
    stub(Array.new(RETRY_DELAYS.size + 1) { resp(Net::HTTPServiceUnavailable, 503) })
    _out, err = capture_io { assert_raises(SystemExit) { api_get('/topics/1') } }
    assert_match(%r{ERROR: .*/topics/1: HTTP 503}, err)
  end

  def test_no_retry_on_404
    calls, waits = stub([resp(Net::HTTPNotFound, 404)])
    capture_io { assert_raises(SystemExit) { api_get('/topics/1') } }
    assert_equal 1, calls.size
    assert_empty waits
  end

  def test_follows_merged_topic_redirect
    calls, = stub([resp(Net::HTTPMovedPermanently, 301, '', 'location' => "#{API}/topics/2?limit=1"),
                   ok('id' => 2)])
    assert_equal({ 'id' => 2 }, api_get('/topics/1', limit: 1))
    assert_equal ["#{API}/topics/1?limit=1", "#{API}/topics/2?limit=1"], calls
  end

  def test_list_pages_with_cursor
    calls, = stub([ok('data' => [1, 2], 'next_cursor' => 'c1'), ok('data' => [3], 'next_cursor' => nil)])
    assert_equal [1, 2, 3], api_list('/topics/1/messages', body: 'full', limit: 200)
    assert_equal ["#{API}/topics/1/messages?body=full&limit=200",
                  "#{API}/topics/1/messages?body=full&limit=200&cursor=c1"], calls
  end
end
