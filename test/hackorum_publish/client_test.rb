require 'minitest/autorun'
require 'json'
require 'socket'
require_relative '../../lib/hackorum_publish/client'
require_relative '../../lib/hackorum_publish/patchsets'

class ClientTest < Minitest::Test
  API = 'https://h.test/api/v1'

  class Fake
    attr_reader :calls

    def initialize(&handler)
      @handler = handler
      @calls = []
    end

    def to_proc
      lambda do |method, uri, headers, body|
        @calls << [method, uri.to_s, headers, body]
        @handler.call(method, uri, headers, body)
      end
    end
  end

  def json(status, obj, headers = {})
    [status, headers, JSON.generate(obj)]
  end

  def client(fake, **opts)
    HackorumPublish::Client.new(api: API, http: fake.to_proc, **opts)
  end

  def test_get_follows_redirect_and_flags_it
    fake = Fake.new do |_m, uri, _h, _b|
      if uri.path == '/api/v1/topics/1/patchsets'
        [301, { 'location' => '/api/v1/topics/2/patchsets?cursor=x' }, '']
      else
        json(200, { 'data' => [] })
      end
    end
    res = client(fake).get('/topics/1/patchsets', cursor: 'x')
    assert res.redirected
    assert_equal({ 'data' => [] }, res.body)
    assert_equal 'https://h.test/api/v1/topics/2/patchsets?cursor=x', fake.calls[1][1]
    assert_equal 'GET', fake.calls[0][0]
    refute fake.calls[0][2].key?('Authorization')
  end

  def test_get_follows_absolute_redirect
    fake = Fake.new do |_m, uri, _h, _b|
      if uri.path.end_with?('/1')
        [302, { 'Location' => 'https://h.test/api/v1/topics/2' }, '']
      else
        json(200, { 'id' => 2 })
      end
    end
    res = client(fake).get('/topics/1')
    assert res.redirected
    assert_equal 2, res.body['id']
  end

  def test_get_no_redirect_flag
    res = client(Fake.new { json(200, {}) }).get('/topics/1')
    refute res.redirected
  end

  def test_get_min_interval_sleeps
    slept = []
    c = client(Fake.new { json(200, {}) }, min_interval: 5, sleep: ->(s) { slept << s })
    c.get('/a')
    assert_empty slept
    c.get('/b')
    assert_equal 1, slept.size
    assert_in_delta 5, slept[0], 0.5
  end

  def test_get_429_retries_once_after_retry_after
    slept = []
    n = 0
    fake = Fake.new do
      n += 1
      n == 1 ? json(429, { 'error' => { 'code' => 'rate_limited' } }, { 'Retry-After' => '7' }) : json(200, { 'ok' => 1 })
    end
    res = client(fake, sleep: ->(s) { slept << s }).get('/a')
    assert_equal({ 'ok' => 1 }, res.body)
    assert_equal [7], slept
    assert_equal 2, fake.calls.size
  end

  def test_get_429_caps_and_gives_up
    slept = []
    fake = Fake.new { json(429, { 'error' => { 'code' => 'rate_limited' } }, { 'retry-after' => '600' }) }
    err = assert_raises(HackorumPublish::Error) { client(fake, sleep: ->(s) { slept << s }).get('/a') }
    assert_equal 429, err.status
    assert_equal [60], slept
    assert_equal 2, fake.calls.size
  end

  def test_error_code_parsed_and_classes
    e = assert_raises(HackorumPublish::Error) { client(Fake.new { json(500, { 'error' => { 'code' => 'boom' } }) }).get('/a') }
    assert_equal 'boom', e.code
    assert e.transient?
    refute e.auth?

    e = assert_raises(HackorumPublish::Error) { client(Fake.new { json(403, { 'error' => { 'code' => 'wrong_token_scope' } }) }).get('/a') }
    assert_equal 'wrong_token_scope', e.code
    assert e.auth?
    refute e.transient?

    e = assert_raises(HackorumPublish::Error) { client(Fake.new { json(422, { 'error' => { 'code' => 'invalid' } }) }).get('/a') }
    refute e.auth?
    refute e.transient?

    e = assert_raises(HackorumPublish::Error) { client(Fake.new { [502, {}, '<html>'] }).get('/a') }
    assert_nil e.code
    assert e.transient?
  end

  def test_get_non_object_body_is_transient_bad_json
    ['<html>', '', '[1]'].each do |b|
      e = assert_raises(HackorumPublish::Error) { client(Fake.new { [200, {}, b] }).get('/a') }
      assert_equal 0, e.status
      assert_equal 'bad_json', e.code
      assert e.transient?
    end
  end

  def test_network_error_is_status_zero
    c = HackorumPublish::Client.new(api: API, http: ->(*) { raise Errno::ECONNREFUSED })
    e = assert_raises(HackorumPublish::Error) { c.get('/a') }
    assert_equal 0, e.status
    assert e.transient?
  end

  def test_put_sends_bearer_and_json
    fake = Fake.new { json(201, {}) }
    status = client(fake, token: 'tok').put_review({ 'rfc_message_id' => 'm' })
    assert_equal 201, status
    m, uri, h, body = fake.calls[0]
    assert_equal 'PUT', m
    assert_equal "#{API}/agentic_reviews", uri
    assert_equal 'Bearer tok', h['Authorization']
    assert_equal 'application/json', h['Content-Type']
    assert_equal '{"rfc_message_id":"m"}', body
  end

  def test_put_encodes_hash_payload_over_real_socket
    srv = TCPServer.new('127.0.0.1', 0)
    got = nil
    t = Thread.new do
      s = srv.accept
      buf = +''
      buf << s.readpartial(4096) until buf.include?("\r\n\r\n")
      len = buf[/content-length: (\d+)/i, 1].to_i
      body = buf.split("\r\n\r\n", 2)[1]
      body << s.readpartial(4096) while body.bytesize < len
      got = body
      s.write("HTTP/1.1 201 Created\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
      s.close
    end
    c = HackorumPublish::Client.new(api: "http://127.0.0.1:#{srv.addr[1]}", token: 't')
    assert_equal 201, c.put_review({ 'rfc_message_id' => 'm', 'counts' => {} })
    t.join
    assert_equal({ 'rfc_message_id' => 'm', 'counts' => {} }, JSON.parse(got))
  ensure
    srv&.close
  end

  def test_put_error_raises
    fake = Fake.new { json(401, { 'error' => { 'code' => 'bad_token' } }) }
    e = assert_raises(HackorumPublish::Error) { client(fake, token: 't').put_review('{}') }
    assert e.auth?
  end

  def test_put_without_token_raises_no_token
    fake = Fake.new { json(200, {}) }
    [nil, ''].each do |t|
      e = assert_raises(HackorumPublish::Error) { client(fake, token: t).put_review('{}') }
      assert_equal 401, e.status
      assert_equal 'no_token', e.code
    end
    assert_empty fake.calls
  end

  def ps(number, branch_name: nil, id: nil)
    { 'message_id' => number, 'rfc_message_id' => "m#{number}@x", 'number' => number,
      'branch' => branch_name ? { 'id' => id || number * 10, 'branch_name' => branch_name } : nil }
  end

  def paged(pages, redirect: false)
    Fake.new do |_m, uri, _h, _b|
      cursor = URI.decode_www_form(uri.query.to_s).to_h['cursor']
      idx = cursor ? cursor.to_i : 0
      nxt = idx + 1 < pages.size ? (idx + 1).to_s : nil
      if redirect && uri.path.include?('/topics/123/')
        [301, { 'Location' => uri.to_s.sub('/topics/123/', '/topics/456/') }, '']
      else
        json(200, { 'data' => pages[idx], 'next_cursor' => nxt })
      end
    end
  end

  def test_lookup_pages_until_number
    fake = paged([[ps(9), ps(8)], [ps(7), ps(5, branch_name: 't123_5', id: 77), ps(4)], [ps(3)]])
    r = HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5)
    assert_equal({ rfc_message_id: 'm5@x', branch_id: 77 }, r)
    assert_equal 2, fake.calls.size
    assert_includes fake.calls[1][1], 'cursor=1'
  end

  def test_lookup_null_branch
    fake = paged([[ps(5)]])
    r = HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5)
    assert_equal({ rfc_message_id: 'm5@x', branch_id: nil }, r)
  end

  def test_lookup_not_found
    fake = paged([[ps(9), ps(8)], [ps(7), ps(6)], [ps(4), ps(3)], [ps(1)]])
    e = assert_raises(HackorumPublish::LookupError) { HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5) }
    assert_equal 'patchset_not_found', e.code
    assert_equal 3, fake.calls.size
  end

  def test_lookup_not_found_exhausted
    fake = paged([[ps(9)]])
    e = assert_raises(HackorumPublish::LookupError) { HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5) }
    assert_equal 'patchset_not_found', e.code
  end

  def test_lookup_repeated_cursor_is_paging_loop
    fake = Fake.new { json(200, { 'data' => [ps(9)], 'next_cursor' => 'a' }) }
    e = assert_raises(HackorumPublish::LookupError) { HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5) }
    assert_equal 'paging_loop', e.code
    assert_equal 2, fake.calls.size
  end

  def test_lookup_stops_after_page_cap
    n = 0
    fake = Fake.new { json(200, { 'data' => [ps(9)], 'next_cursor' => (n += 1).to_s }) }
    e = assert_raises(HackorumPublish::LookupError) { HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5) }
    assert_equal 'paging_loop', e.code
    assert_equal 50, fake.calls.size
  end

  def test_lookup_merged_requires_branch_name
    fake = paged([[ps(5, branch_name: 't999_5')]], redirect: true)
    e = assert_raises(HackorumPublish::LookupError) { HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5) }
    assert_equal 'merged_mismatch', e.code

    fake = paged([[ps(5, branch_name: 't123_5')]], redirect: true)
    r = HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5)
    assert_equal 'm5@x', r[:rfc_message_id]

    fake = paged([[ps(5)]], redirect: true)
    e = assert_raises(HackorumPublish::LookupError) { HackorumPublish::Patchsets.lookup(client(fake), topic_id: 123, version: 5) }
    assert_equal 'merged_mismatch', e.code
  end

  def committed(topic, branch, branch_id: 7)
    fake = Fake.new do |_m, uri, _h, _b|
      uri.path.include?('/branches/') ? json(200, branch) : json(200, topic)
    end
    [HackorumPublish::Patchsets.committed?(client(fake), topic_id: 1, branch_id: branch_id), fake]
  end

  def test_committed_by_commitfest
    r, fake = committed({ 'commitfest' => { 'committed' => true, 'status' => 'x' } }, {})
    assert r
    assert_equal 1, fake.calls.size
    r, = committed({ 'commitfest' => { 'status' => 'Committed' } }, {})
    assert r
  end

  def test_committed_by_branch_state_reason
    r, = committed({ 'commitfest' => nil }, { 'state' => 'wont_retry', 'state_reason' => 'committed' })
    assert r
  end

  def test_not_committed
    r, = committed({ 'commitfest' => { 'committed' => false, 'status' => 'Needs review' } }, { 'state_reason' => nil })
    refute r
    r, fake = committed({ 'commitfest' => nil }, {}, branch_id: nil)
    refute r
    assert_equal 1, fake.calls.size
  end
end
