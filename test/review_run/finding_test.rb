require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'

require_relative '../../lib/review_run/finding'

class FindingTest < Minitest::Test
  FULL = <<~F
    ---
    id: F001
    kind: code
    title: Off by one
    severity: BUG
    post: POST
    state: open
    list: new
    posted_in: v2
    dismissed_by: nobody
    found_by:
    - claude
    - codex
    first_seen: v1
    location: src/a.c:10
    origin: new
    repro: tests/F001.sh
    verified: repro
    history:
    - v: 1
      state: open
    ---
    Body text here.

    More.
  F

  def test_parse_roundtrip
    Dir.mktmpdir do |d|
      a = File.join(d, 'a.md')
      b = File.join(d, 'b.md')
      File.write(a, FULL)
      f = ReviewRun::Finding.parse(a)
      assert_equal 'F001', f.id
      f.write(b)
      g = ReviewRun::Finding.parse(b)
      assert_equal f.header, g.header
      assert_equal f.body, g.body
      assert_equal %w[id kind title severity post state list posted_in dismissed_by found_by first_seen location origin repro verified history],
                   g.header.keys
    end
  end

  def test_write_puts_unknown_keys_last
    Dir.mktmpdir do |d|
      a = File.join(d, 'a.md')
      File.write(a, "---\nzzz: 1\ntitle: t\nid: F002\n---\nx\n")
      f = ReviewRun::Finding.parse(a)
      f.write(a)
      assert_equal %w[id title zzz], ReviewRun::Finding.parse(a).header.keys
    end
  end

  def test_parse_rejects_unknown_severity
    Dir.mktmpdir do |d|
      a = File.join(d, 'a.md')
      File.write(a, FULL.sub('severity: BUG', 'severity: MINOR'))
      assert_raises(ReviewRun::Finding::Error) { ReviewRun::Finding.parse(a) }
    end
  end

  def test_parse_rejects_missing_front_matter
    Dir.mktmpdir do |d|
      a = File.join(d, 'a.md')
      File.write(a, "just text\n")
      assert_raises(ReviewRun::Finding::Error) { ReviewRun::Finding.parse(a) }
    end
  end

  def test_parse_rejects_bad_yaml_and_missing_id
    Dir.mktmpdir do |d|
      a = File.join(d, 'a.md')
      File.write(a, "---\nid: [\n---\nx\n")
      assert_raises(ReviewRun::Finding::Error) { ReviewRun::Finding.parse(a) }
      File.write(a, "---\ntitle: t\n---\nx\n")
      assert_raises(ReviewRun::Finding::Error) { ReviewRun::Finding.parse(a) }
    end
  end

  def test_optional_keys_may_be_missing_or_null
    Dir.mktmpdir do |d|
      a = File.join(d, 'a.md')
      File.write(a, "---\nid: F003\ntitle: t\nseverity:\n---\nx\n")
      assert_equal 'F003', ReviewRun::Finding.parse(a).id
    end
  end

  def test_next_id
    Dir.mktmpdir do |d|
      assert_equal 'F001', ReviewRun::Finding.next_id(d)
      %w[v1/findings/F001.md v3/findings/F009.md v3/findings/F010.md].each do |p|
        FileUtils.mkdir_p(File.dirname(File.join(d, p)))
        File.write(File.join(d, p), '')
      end
      assert_equal 'F011', ReviewRun::Finding.next_id(d)
    end
  end

  def test_format_id
    assert_equal 'F007', ReviewRun::Finding.format_id(7)
    assert_equal 'F1234', ReviewRun::Finding.format_id(1234)
  end

  def test_append_history_replaces_same_version
    Dir.mktmpdir do |d|
      a = File.join(d, 'a.md')
      File.write(a, FULL)
      f = ReviewRun::Finding.parse(a)
      f.append_history(v: 5, state: 'open')
      f.append_history(v: 5, state: 'fixed', repro: 'OK')
      v5 = f.header['history'].select { |h| h['v'] == 5 }
      assert_equal [{ 'v' => 5, 'state' => 'fixed', 'repro' => 'OK' }], v5
      assert_equal 2, f.header['history'].size
    end
  end
end
