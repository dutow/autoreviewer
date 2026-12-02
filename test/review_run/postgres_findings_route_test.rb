require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'yaml'
require 'json'
require 'open3'

require_relative '../../lib/review_run/manifest'
require_relative '../../lib/review_run/runner'

# reads the live workspace files
class PostgresFindingsRouteTest < Minitest::Test
  BASE = File.expand_path('../..', __dir__)
  WS = File.join(BASE, 'workspace')
  PHASES = File.join(WS, '.claude', 'review-phases', 'postgres', 'phases.yaml')
  PROMPT = File.join(WS, '.claude', 'commands', 'postgres', 'review-patch-findings.md')
  LIB = File.join(WS, 'postgres', 'repro-lib.sh')

  def setup
    skip 'workspace absent' unless File.exist?(File.join(WS, 'postgres', 'project.yaml'))
  end

  def test_manifest_has_findings_route
    phases = ReviewRun::Manifest.load(PHASES).route('findings')
    assert_equal 1, phases.size
    ph = phases.first
    assert_equal 'review', ph.name
    assert_equal 2, ph.format
    assert_equal '05-summary.md', ph.output
    assert_equal File.realpath(PROMPT), File.realpath(ReviewRun::Manifest.load(PHASES).prompt_path(ph))
  end

  def test_single_route_unchanged
    ph = ReviewRun::Manifest.load(PHASES).route('single').first
    assert_equal 1, ph.format
    assert_match(%r{/review-patch\.md\z}, ph.prompt)
  end

  def test_render_findings_prompt
    topic = Dir.glob(File.join(WS, 'postgres', 'review', '*', 'metadata.json')).map { |p| File.basename(File.dirname(p)) }.min
    skip 'no reviewed topic' unless topic
    Dir.mktmpdir do |state|
      runner = ReviewRun::Runner.new(base_dir: BASE, workspace_dir: WS, state_dir: state, out: StringIO.new)
      text = runner.render(project: 'postgres', topic: topic, phase: 'review', route: 'findings')
      %w[rerun.json F<n> RESULT: 02-checks.md assessment.md bin/findings-build repro-lib.sh 06-reply-draft.md
         dismissed_by first_seen].each { |s| assert_includes text, s }
      refute_includes text, '$OUTDIR'
      refute_includes text, '$ARGUMENTS'
      refute_includes text, '03-review-validated.md` with'
      assert text.ascii_only?, 'prompt must be ASCII'
    end
  end

  def test_prompt_header_keys_and_enums
    text = File.read(PROMPT)
    %w[id kind title severity post state list posted_in dismissed_by found_by first_seen location origin repro verified
       history].each { |k| assert_match(/^#{k}:/, text, "header key #{k}") }
    ['code | design', 'BUG | LIKELY_BUG | SUSPICIOUS | RISKY | NITPICK | TYPO', 'POST | POST-MINOR | FYI',
     'open | fixed | withdrawn | closed | regressed | dismissed', 'new | known | under_discussion | posted | fixed',
     'new | pre-existing', 'repro | reading'].each { |e| assert_includes text, e }
  end

  def test_lib_is_ascii
    assert File.read(LIB).ascii_only?
  end

  # REPRO_PGBIN: another install, when the master build does not run on this host (container libs)
  def pgbin
    bin = ENV['REPRO_PGBIN']
    unless bin
      cfg = YAML.safe_load_file(File.join(WS, 'postgres', 'project.yaml')).dig('build', 'default_config')
      bin = File.join(WS, 'postgres', 'builds', 'master', cfg, 'install', 'bin')
    end
    initdb = File.join(bin, 'initdb')
    skip "no initdb in #{bin}" unless File.executable?(initdb)
    _, st = Open3.capture2e(initdb, '--version')
    skip "#{initdb} does not run here" unless st.success?
    bin
  end

  # sample script in a git repo laid out like the workspace, sourcing the lib with the prompt's line
  def run_repro(body)
    bin = pgbin
    source = File.read(PROMPT)[/^source "\$\(git .*repro-lib\.sh"$/]
    refute_nil source, 'prompt shows the source line'
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, 'postgres'))
      FileUtils.cp(LIB, File.join(root, 'postgres', 'repro-lib.sh'))
      out = File.join(root, 'postgres', 'findings', 't1', 'v1')
      FileUtils.mkdir_p(File.join(out, 'tests'))
      system('git', '-C', root, 'init', '-q', exception: true)
      script = File.join(out, 'tests', 'F001.sh')
      File.write(script, "#!/bin/bash\n#{source}\n#{body}\n")
      work = File.join(root, 'work')
      FileUtils.mkdir_p(work)
      env = ENV.keys.grep(/\APG/).to_h { |k| [k, nil] }.merge('PGBIN' => bin, 'WORKDIR' => work, 'PGPORT' => '54999')
      output, st = Open3.capture2e(env, 'bash', script, chdir: out)
      left = Dir.glob(File.join(work, '**', 'postmaster.pid'))
      [st.exitstatus, output, left]
    end
  end

  def test_repro_ok
    code, out, left = run_repro(<<~SH)
      pg_init
      pg_start
      v=$(psql_q 'select 1')
      [ "$v" = 1 ] || result BUG "got $v"
      result OK "select 1 returned 1"
    SH
    assert_equal 0, code, out
    assert_equal 'RESULT: OK select 1 returned 1', out.lines.last.chomp
    assert_empty left
  end

  def test_repro_bug
    code, out, left = run_repro("pg_init\npg_start\npsql_q 'select 1' >/dev/null\nresult BUG x")
    assert_equal 1, code, out
    assert_equal 'RESULT: BUG x', out.lines.last.chomp
    assert_empty left
  end

  def test_repro_skip_and_no_result
    code, out, = run_repro('result SKIP gone')
    assert_equal 2, code, out
    assert_equal 'RESULT: SKIP gone', out.lines.last.chomp
    code, out, left = run_repro("pg_init\npg_start\nfalse")
    assert_equal 2, code, out
    assert_match(/\ARESULT: SKIP /, out.lines.last)
    assert_empty left
  end

  def test_repro_sql_error_fails_psql_q
    code, out, = run_repro(<<~SH)
      pg_init
      pg_start
      if psql_q 'select nosuchcol from pg_class' 2>/dev/null; then result BUG ran; fi
      result OK "error raised"
    SH
    assert_equal 0, code, out
  end
end
