require 'minitest/autorun'
require 'json'
require 'time'
require_relative '../../lib/hackorum_publish/payload'

class PayloadTest < Minitest::Test
  FIX = File.expand_path('../fixtures/hackorum_publish', __dir__)
  NOW = Time.utc(2026, 12, 11, 12, 0, 0)

  def reader(name)
    ->(rel) { File.exist?(File.join(FIX, name, rel)) ? File.read(File.join(FIX, name, rel)) : nil }
  end

  def memread(files)
    ->(rel) { files[rel] }
  end

  def build(read, topic: 't1', version: 1)
    HackorumPublish::Payload.build(read: read, project: 'postgres', topic: topic,
                                   version: version, site_url: 'https://s', now: NOW)
  end

  def verdict(summary, fj = nil)
    HackorumPublish::Verdict.from(summary, fj)
  end

  def test_verdict_design_and_readiness
    assert_equal ['Design OK; needs work', 'orange'],
                 verdict("**Design verdict:** CHECKED_NO_OBJECTION -- x\n**Readiness:** needs work: y")
  end

  def test_verdict_worst_color
    assert_equal ['Mechanism doubt; ready for commit', 'red'],
                 verdict("**Design verdict:** MECHANISM_DOUBT\n**Readiness:** ready for commit")
  end

  def test_verdict_no_defects_variants
    ['no code defects found', 'No defects found in the patch', 'code is fine'].each do |r|
      text, = verdict("**Design verdict:** OPEN_QUESTIONS\n**Readiness:** #{r}")
      assert_equal 'Open questions; no defects found', text, r
    end
  end

  def test_verdict_longest_fits
    text, color = verdict("**Design verdict:** SIMPLER_DESIGN_EXISTS\n**Readiness:** no defects found")
    assert_equal 39, text.length
    assert_equal 'orange', color
  end

  def test_verdict_unmatched_readiness_falls_back_to_open_post
    fj = { 'format' => 2, 'findings' => [{ 'state' => 'open', 'post' => 'POST' }] }
    assert_equal ['Open questions; needs work', 'orange'],
                 verdict("**Design verdict:** OPEN_QUESTIONS\n**Readiness:** 0001 looks ok", fj)
  end

  def test_verdict_unmatched_readiness_dropped
    fj = { 'format' => 2, 'findings' => [{ 'state' => 'open', 'post' => 'FYI' },
                                         { 'state' => 'fixed', 'post' => 'POST' }] }
    assert_equal ['Open questions', 'gray'],
                 verdict("**Design verdict:** OPEN_QUESTIONS\n**Readiness:** 0001 looks ok", fj)
  end

  def test_verdict_readiness_alone
    assert_equal ['close to commit', 'green'], verdict('**Readiness:** Close to commit, nits')
  end

  def test_verdict_missing_both
    assert_equal [nil, nil], verdict("just prose\n")
  end

  def test_payload_format2
    p = build(reader('format2'), topic: 't260247', version: 5)
    assert_equal %w[url reviewed_at counts verdict verdict_color findings], p.keys
    assert_equal 'https://s/p/postgres/t/t260247/v/5', p['url']
    assert_equal '2026-12-10T19:42:35Z', p['reviewed_at']
    assert_equal({ 'bug' => 0, 'likely_bug' => 0, 'suspicious' => 0, 'risky' => 1, 'nitpick' => 1, 'typo' => 0 },
                 p['counts'])
    assert_equal 'Open questions; no defects found', p['verdict']
    f1 = p['findings'].find { |f| f['id'] == 'F001' }
    assert_equal({ 'id' => 'F001', 'category' => 'bug',
                   'text' => 'A background REPACK job prevents the table owner from signaling its decoding worker',
                   'url' => 'https://s/p/postgres/t/t260247/v/5/f/findings/F001.md',
                   'status' => 'fixed' }, f1)
    assert_equal %w[F003 F004], p['findings'].select { |f| f['status'] == 'open' }.map { |f| f['id'] }.sort
    assert_equal 'F003', p['findings'].first['id']
  end

  def test_payload_status_mapping
    fj = { 'format' => 2, 'severity' => {}, 'findings' => %w[open fixed withdrawn dismissed closed].each_with_index.map do |s, i|
      { 'id' => "F00#{i}", 'title' => 't', 'severity' => 'RISKY', 'state' => s }
    end }
    p = build(memread('findings.json' => fj.to_json))
    assert_equal %w[open fixed withdrawn withdrawn withdrawn],
                 p['findings'].sort_by { |f| f['id'] }.map { |f| f['status'] }
  end

  def test_payload_old_format_has_no_findings
    p = build(reader('old_verdict'), topic: 't139284', version: 14)
    assert_equal 'Design OK; no defects found', p['verdict']
    assert_equal 'green', p['verdict_color']
    refute p.key?('findings')
    assert_equal 1, p['counts']['nitpick']
  end

  def test_payload_null_severity_not_counted
    fj = { 'severity' => { 'BUG' => 1 }, 'findings' => [{ 'title' => 'x', 'severity' => nil }] }
    p = build(memread('findings.json' => fj.to_json))
    assert_equal({ 'bug' => 1 }, p['counts'])
  end

  def test_payload_prose_only
    p = build(reader('prose_only'), topic: 't92146')
    refute p.key?('verdict')
    refute p.key?('verdict_color')
    refute p.key?('findings')
    assert_equal 1, p['counts']['likely_bug']
  end

  def test_payload_text_cut_and_one_line
    title = "line one\n\n  line   two " + ('x' * 600)
    fj = { 'format' => 2, 'severity' => {},
           'findings' => [{ 'id' => 'F001', 'title' => title, 'severity' => 'TYPO', 'state' => 'open' }] }
    t = build(memread('findings.json' => fj.to_json))['findings'][0]['text']
    assert_equal 500, t.length
    assert t.end_with?('...')
    refute_match(/\s{2}|\n/, t)
  end

  def test_payload_findings_cap_open_first
    list = (1..310).map do |i|
      { 'id' => format('F%03d', i), 'title' => 't', 'severity' => 'RISKY',
        'state' => i > 305 ? 'open' : 'fixed' }
    end
    fj = { 'format' => 2, 'severity' => {}, 'findings' => list }
    out = build(memread('findings.json' => fj.to_json))['findings']
    assert_equal 300, out.length
    assert_equal %w[F306 F307 F308 F309 F310], out.select { |f| f['status'] == 'open' }.map { |f| f['id'] }.sort
  end

  def test_payload_skips_blank_title_and_bad_severity
    list = [
      { 'id' => 'F001', 'title' => "  \n ", 'severity' => 'BUG', 'state' => 'open' },
      { 'id' => 'F002', 'title' => 't', 'severity' => 'WEIRD', 'state' => 'open' },
      { 'id' => 'F003', 'title' => 't', 'severity' => 'Typo', 'state' => 'open' }
    ]
    fj = { 'format' => 2, 'severity' => { 'BUG' => 0, 'WEIRD' => 2, 'TYPO' => 1 }, 'findings' => list }
    p = build(memread('findings.json' => fj.to_json))
    assert_equal ['F003'], p['findings'].map { |f| f['id'] }
    assert_equal({ 'bug' => 0, 'typo' => 1 }, p['counts'])
  end

  def test_payload_reviewed_at_non_string
    files = { 'findings.json' => '{"severity":{}}', 'metadata.json' => '{"reviewed_at":123}' }
    assert_equal NOW.iso8601, build(memread(files))['reviewed_at']
  end

  def test_payload_reviewed_at_clamped
    files = { 'findings.json' => '{"severity":{}}', 'metadata.json' => '{"reviewed_at":"2030-01-01T00:00:00Z"}' }
    assert_equal NOW.iso8601, build(memread(files))['reviewed_at']
  end

  def test_payload_nil_without_findings_json
    assert_nil build(memread({}))
    assert_nil build(memread('findings.json' => '{bad'))
  end

  def test_reviewed_at
    r = memread('metadata.json' => '{"reviewed_at":"2026-12-10T19:42:35Z"}')
    assert_equal Time.utc(2026, 12, 10, 19, 42, 35), HackorumPublish::Payload.reviewed_at(read: r)
    assert_nil HackorumPublish::Payload.reviewed_at(read: memread({}))
  end

  def test_finished_marker_and_legacy
    pl = HackorumPublish::Payload
    done = memread('metadata.json' => '{"completed_at":"2026-12-10T20:00:00Z"}')
    assert pl.finished?(read: done, marker: true)
    refute pl.finished?(read: memread('metadata.json' => '{"reviewed_at":"x"}'), marker: true)
    refute pl.finished?(read: memread({}), marker: true)
    both = memread('05-summary.md' => 's', 'findings.json' => '{}')
    assert pl.finished?(read: both, marker: false)
    refute pl.finished?(read: memread('findings.json' => '{}'), marker: false)
    started = { '05-summary.md' => 's', 'findings.json' => '{}' }
    refute pl.finished?(read: memread(started.merge('metadata.json' => '{"started_at":"x"}')), marker: false)
    assert pl.finished?(read: memread(started.merge('metadata.json' => '{"started_at":"x","completed_at":"y"}')),
                        marker: false)
    assert pl.finished?(read: memread(started.merge('metadata.json' => '{"reviewed_at":"x"}')), marker: false)
  end
end
