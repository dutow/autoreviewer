require 'tmpdir'
require 'fileutils'
require 'open3'

module GitHelper
  def setup_git_repo(upstream: true)
    @git_tmp = Dir.mktmpdir('hp-git')
    @remote = File.join(@git_tmp, 'remote.git')
    @repo = File.join(@git_tmp, 'repo')
    git(@git_tmp, 'init', '--bare', '-q', @remote)
    git(@git_tmp, 'init', '-q', '-b', 'main', @repo)
    git(@repo, 'config', 'user.name', 'Test')
    git(@repo, 'config', 'user.email', 'test@example.invalid')
    git(@repo, 'config', 'commit.gpgsign', 'false')
    git(@repo, 'remote', 'add', 'origin', @remote)
    File.write(File.join(@repo, 'README'), "x\n")
    commit_all('init')
    git(@repo, 'push', '-q', '-u', 'origin', 'main') if upstream
  end

  def teardown_git_repo
    FileUtils.remove_entry(@git_tmp) if @git_tmp
  end

  def write_review_file(project, topic, version, relpath, content)
    path = File.join(@repo, project, 'findings', topic, "v#{version}", relpath)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  def commit_all(msg = 'c')
    git(@repo, 'add', '-A')
    git(@repo, 'commit', '-q', '-m', msg)
  end

  def push_repo
    git(@repo, 'push', '-q')
  end

  def git(dir, *args)
    out, err, st = Open3.capture3('git', '-C', dir, *args)
    raise "git #{args.join(' ')} failed: #{err}" unless st.success?
    out
  end
end
