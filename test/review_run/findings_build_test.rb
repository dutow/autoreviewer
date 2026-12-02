require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'yaml'
require 'open3'

require_relative '../../lib/review_run/findings_build'

class FindingsBuildTest < Minitest::Test
  BIN = File.expand_path('../../bin/findings-build', __dir__)

  def setup
    @root = Dir.mktmpdir('fb')
    @topic_dir = File.join(@root, 'findings', 't1')
    @vdir = File.join(@topic_dir, 'v2')
    FileUtils.mkdir_p(File.join(@vdir, 'findings'))
    build_fixture
  end

  def teardown
    FileUtils.rm_rf(@root)
  end

  def finding(id, body: "## Post\n\nPost text #{id}.\n", **h)
    header = { 'id' => id, 'kind' => 'code', 'title' => "Title #{id}", 'severity' => 'BUG', 'post' => 'POST',
               'state' => 'open', 'list' => 'new', 'found_by' => ['claude'], 'first_seen' => 2,
               'location' => 'a.c:1', 'origin' => 'new', 'repro' => nil, 'verified' => 'reading',
               'history' => [{ 'v' => 2, 'repro' => nil, 'state' => h[:state] || 'open' }] }
    header.merge!(h.transform_keys(&:to_s))
    File.write(File.join(@vdir, 'findings', "#{id}.md"), "#{YAML.dump(header)}---\n#{body}")
  end

  def build_fixture
    finding('F001', first_seen: 1, verified: 'repro', repro: 'tests/F001.sh',
                    history: [{ 'v' => 1, 'repro' => 1, 'state' => 'open' }, { 'v' => 2, 'repro' => 1, 'state' => 'open' }])
    finding('F002', severity: 'RISKY', post: 'POST-MINOR', found_by: %w[claude codex], body: "Intro paragraph.\n\nMore.\n")
    finding('F003', kind: 'design', severity: 'SUSPICIOUS', found_by: ['codex'])
    finding('F004', severity: 'NITPICK', post: 'FYI', found_by: ['codex'], location: 'b.c:9')
    finding('F005', state: 'withdrawn')
    finding('F006', state: 'dismissed', found_by: ['codex'], dismissed_by: 'tom 2026-11-01')
    finding('F007', state: 'fixed', first_seen: 1, verified: 'repro', repro: 'tests/F007.sh',
                    history: [{ 'v' => 1, 'repro' => 1, 'state' => 'open' }, { 'v' => 2, 'repro' => 0, 'state' => 'fixed' }])
    write_assessment(idea: 'ENDORSED -- wanted')
    File.write(File.join(@vdir, '02-checks.md'),
               "# Checks\n\n## Audits\n\nstuff\n\n## What was checked\n\nChecked: build.\nNot checked: windows.\n\n## Other\n\nx\n")
    write_usage(%w[claude codex])
  end

  def write_assessment(idea:, post: 'whatever')
    File.write(File.join(@vdir, 'assessment.md'), <<~MD)
      **Post:** #{post}
      **Idea verdict:** #{idea}
      **Design verdict:** CHECKED_NO_OBJECTION -- ok
      **Readiness:** needs work: F001

      Patch does a thing. Blocked on F001.
    MD
  end

  def write_usage(agents)
    File.write(File.join(@vdir, 'usage.json'),
               JSON.generate('phases' => agents.map { |a| { 'phase' => 'review', 'agent' => a, 'status' => 'ok' } }))
  end

  def build
    fb = ReviewRun::FindingsBuild.new(vdir: @vdir, topic_dir: @topic_dir)
    warnings = fb.run
    [warnings, JSON.parse(File.read(File.join(@vdir, 'findings.json'))), File.read(File.join(@vdir, '05-summary.md'))]
  end

  def test_counts_and_sections
    warnings, data, = build
    assert_empty warnings
    assert_equal 2, data['format']
    assert_equal({ 'BUG' => 1, 'LIKELY_BUG' => 0, 'SUSPICIOUS' => 1, 'RISKY' => 1, 'NITPICK' => 1, 'TYPO' => 0 },
                 data['severity'])
    assert_equal 3, data['post']
    assert_equal 1, data['fyi']
    assert_equal 1, data['withdrawn']
    sections = data['findings'].to_h { |f| [f['id'], f['section']] }
    assert_equal({ 'F001' => 'confirmed', 'F002' => 'trivial', 'F003' => 'trivial', 'F004' => 'trivial',
                   'F005' => 'withdrawn', 'F006' => 'dismissed', 'F007' => 'fixed' }, sections)
    f1 = data['findings'].first
    assert_equal %w[id title kind severity post state list verified repro found_by history section].sort, f1.keys.sort
  end

  def test_postable_order
    _, _, md = build
    assert_equal %w[Title\ F001 Title\ F002 Title\ F003], md.scan(/^### \d\. (Title F\d+)/).flatten
    assert_includes md, '### 1. Title F001 (new, reproduced, unposted since v1) (Found by: claude)'
    assert_includes md, '### 2. Title F002 (new, from the hunk) (Found by: claude, codex)'
    assert_includes md, '### 3. Title F003 (new, design question) (Found by: codex)'
    assert_includes md, 'Post text F001.'
    assert_includes md, 'Intro paragraph.'
    refute_includes md, 'More.'
  end

  def test_design_first_when_idea_unsettled
    write_assessment(idea: 'UNSETTLED -- unclear')
    _, _, md = build
    assert_equal %w[Title\ F003 Title\ F001 Title\ F002], md.scan(/^### \d\. (Title F\d+)/).flatten
  end

  def test_post_line_generated
    _, _, md = build
    assert_match(/\A# Review Summary: t1 v2\n\n\*\*Post:\*\* yes, 3 points\n\*\*Idea verdict:\*\* ENDORSED -- wanted\n/, md)
    assert_includes md, "**Readiness:** needs work: F001\n"
    assert_includes md, "## Assessment\n\nPatch does a thing."
  end

  def test_agent_post_line_kept_for_moot_and_optional
    write_assessment(idea: 'ENDORSED', post: 'moot (committed)')
    _, _, md = build
    assert_includes md, '**Post:** moot (committed)'
    write_assessment(idea: 'ENDORSED', post: 'optional +1 (clean)')
    File.delete(*Dir.glob(File.join(@vdir, 'findings', 'F00[1-3].md')))
    _, _, md = build
    assert_includes md, '**Post:** optional +1 (clean)'
  end

  def test_short_form_when_nothing_to_post
    File.delete(*Dir.glob(File.join(@vdir, 'findings', 'F00[1-3].md')))
    _, _, md = build
    assert_includes md, '**Post:** nothing to post'
    assert_includes md, "## What was checked\n\nChecked: build."
    assert_includes md, '## FYI Findings'
    assert_includes md, 'Title F004'
    %w[Postable Assessment Dismissed Withdrawn History Statistics].each { |s| refute_includes md, "## #{s}" }
    refute_includes md, 'stuff'
  end

  def test_full_form_sections
    _, _, md = build
    ['## Postable points', '## What was checked', '## FYI Findings', '## Dismissed', '## Withdrawn Findings',
     '## Test Cases Written', '## History', '## Statistics'].each { |s| assert_includes md, s }
    assert_includes md, 'tests/F001.sh'
    assert_includes md, 'tom 2026-11-01'
    assert_match(/\A[\x00-\x7F]*\z/, md)
  end

  def test_history_table
    _, _, md = build
    assert_includes md, '| Finding | v1 | v2 |'
    assert_match(/\| F001 .*\| open\/1 \| open\/1 \|/, md)
    assert_match(/\| F007 .*\| open\/1 \| fixed\/0 \|/, md)
    assert_match(/\| F002 .*\| - \| open\/- \|/, md)
  end

  def test_credits_unique_only_multi_agent
    _, data, = build
    assert_equal({ 'claude' => { 'reported' => 3, 'unique' => 2, 'post' => 3, 'withdrawn' => 1 },
                   'codex' => { 'reported' => 4, 'unique' => 3, 'post' => 3, 'withdrawn' => 0 } }, data['credits'])
    write_usage(%w[claude])
    File.delete(*Dir.glob(File.join(@vdir, 'findings', 'F00[2-4].md')), File.join(@vdir, 'findings', 'F006.md'))
    _, data, = build
    assert_equal({ 'claude' => { 'reported' => 2, 'unique' => 0, 'post' => 2, 'withdrawn' => 1 } }, data['credits'])
  end

  def test_malformed_file_skipped
    File.write(File.join(@vdir, 'findings', 'F008.md'), "no front matter\n")
    warnings, data, = build
    assert_equal 1, warnings.size
    assert_match(/F008\.md/, warnings.first)
    assert_equal 7, data['findings'].size
    assert_equal 3, data['post']
  end

  def test_missing_assessment
    File.delete(File.join(@vdir, 'assessment.md'))
    warnings, _, md = build
    assert_equal 1, warnings.size
    assert_includes md, '**Post:** yes, 3 points'
    assert_includes md, '**Idea verdict:** unknown'
    assert_includes md, '**Readiness:** unknown'
  end

  def test_cli_uses_current_version
    proj = Dir.mktmpdir('fbproj')
    FileUtils.mkdir_p(File.join(proj, 'review', 't1'))
    File.write(File.join(proj, 'project.yaml'), "name: p\n")
    File.write(File.join(proj, 'review', 't1', 'metadata.json'), '{"version": 2}')
    FileUtils.cp_r(File.join(@root, 'findings'), proj)
    FileUtils.rm_rf(File.join(proj, 'findings', 't1', 'v2', 'findings.json'))
    File.write(File.join(proj, 'findings', 't1', 'v2', 'findings', 'F008.md'), 'broken')
    out, err, st = Open3.capture3(BIN, '--project', File.join(proj, 'project.yaml'), 't1')
    assert st.success?, err
    assert_match(/F008\.md/, err)
    assert File.exist?(File.join(proj, 'findings', 't1', 'v2', 'findings.json'))
    assert File.exist?(File.join(proj, 'findings', 't1', 'v2', '05-summary.md'))
    _, _, st = Open3.capture3(BIN, '--project', File.join(proj, 'project.yaml'), 'nope')
    refute st.success?
    _, _, st = Open3.capture3(BIN)
    refute st.success?
    FileUtils.rm_rf(proj)
    assert_match(/wrote/, out)
  end
end
