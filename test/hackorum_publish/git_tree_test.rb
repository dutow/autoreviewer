require 'minitest/autorun'
require_relative 'git_helper'
require_relative '../../lib/hackorum_publish/git_tree'

class GitTreeTest < Minitest::Test
  include GitHelper

  def setup
    setup_git_repo
  end

  def teardown
    teardown_git_repo
  end

  def tree
    HackorumPublish::GitTree.new(repo: @repo, ref: HackorumPublish::GitTree.upstream(@repo))
  end

  def test_upstream_nil_without_tracking
    teardown_git_repo
    setup_git_repo(upstream: false)
    assert_nil HackorumPublish::GitTree.upstream(@repo)
  end

  def test_upstream_name
    assert_equal 'origin/main', HackorumPublish::GitTree.upstream(@repo)
  end

  def test_latest_versions_from_pushed_ref_only
    write_review_file('postgres', 't1', 1, 'metadata.json', '{}')
    commit_all
    push_repo
    write_review_file('postgres', 't1', 2, 'metadata.json', '{}')
    commit_all
    lv = tree.latest_versions('postgres')
    assert_equal [1], lv.keys.map { |k| lv[k][:version] }
    assert_equal [1], tree.versions('postgres', 't1')
    write_review_file('postgres', 't1', 1, 'metadata.json', '{"edit":1}')
    assert_equal '{}', tree.reader('postgres', 't1', 1).call('metadata.json')
    push_repo
    assert_equal 2, tree.latest_versions('postgres')['t1'][:version]
    assert_equal [2, 1], tree.versions('postgres', 't1')
  end

  def test_latest_versions_numeric_order_and_tree_sha
    write_review_file('postgres', 't1', 9, 'a', '1')
    write_review_file('postgres', 't1', 10, 'a', '1')
    commit_all
    push_repo
    lv = tree.latest_versions('postgres')['t1']
    assert_equal 10, lv[:version]
    assert_equal git(@repo, 'rev-parse', 'origin/main:postgres/findings/t1/v10').strip, lv[:tree]
  end

  def test_reader_reads_ref_content
    write_review_file('postgres', 't1', 1, 'findings/F001.md', 'hello')
    commit_all
    push_repo
    r = tree.reader('postgres', 't1', 1)
    assert_equal 'hello', r.call('findings/F001.md')
    assert_nil r.call('missing')
  end

  def test_skips_non_t_topics
    write_review_file('postgres', 'c0abc', 1, 'a', '1')
    write_review_file('postgres', 't2', 1, 'a', '1')
    commit_all
    push_repo
    assert_equal ['t2'], tree.latest_versions('postgres').keys
  end

  def test_empty_when_no_findings_dir
    assert_equal({}, tree.latest_versions('postgres'))
  end

  def test_all_versions_groups_descending
    write_review_file('postgres', 't1', 2, 'a', '1')
    write_review_file('postgres', 't1', 10, 'a', '1')
    write_review_file('postgres', 't2', 1, 'a', '1')
    write_review_file('postgres', 'c0abc', 1, 'a', '1')
    commit_all
    push_repo
    assert_equal({ 't1' => [10, 2], 't2' => [1] }, tree.all_versions('postgres'))
  end
end
