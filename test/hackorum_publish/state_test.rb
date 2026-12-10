require 'minitest/autorun'
require 'tmpdir'
require_relative '../../lib/hackorum_publish/state'

class StateTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir('hp-state')
    @path = File.join(@dir, 'sub', 'state.json')
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def test_update_preserves_other_projects
    s = HackorumPublish::State.new(@path)
    s.update('a') { |h| h['since'] = '1' }
    s.update('b') { |h| h['since'] = '2' }
    assert_equal({ 'since' => '1' }, s.get('a'))
    assert_equal({ 'since' => '2' }, s.get('b'))
    assert_equal({}, s.get('zzz'))
  end

  def test_get_is_deep_copy
    s = HackorumPublish::State.new(@path)
    s.update('a') { |h| (h['trees'] ||= {})['t1'] = 'x' }
    s.get('a')['trees']['t1'] = 'y'
    assert_equal 'x', s.get('a')['trees']['t1']
  end

  def test_update_rereads_file
    s1 = HackorumPublish::State.new(@path)
    s1.update('a') { |h| h['since'] = '1' }
    HackorumPublish::State.new(@path).update('b') { |h| h['since'] = '2' }
    s1.update('a') { |h| h['x'] = 1 }
    assert_equal({ 'since' => '2' }, s1.get('b'))
    assert_equal({ 'since' => '1', 'x' => 1 }, s1.get('a'))
  end

  def test_corrupt_file_starts_empty
    FileUtils.mkdir_p(File.dirname(@path))
    File.write(@path, '{nope')
    s = HackorumPublish::State.new(@path)
    _, err = capture_io { assert_equal({}, s.get('a')) }
    assert_match(/state/i, err)
    capture_io { s.update('a') { |h| h['since'] = '1' } }
    assert_equal({ 'since' => '1' }, s.get('a'))
  end
end
