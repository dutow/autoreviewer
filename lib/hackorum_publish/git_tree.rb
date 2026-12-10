require 'open3'

module HackorumPublish
  class GitTree
    def self.upstream(repo)
      out, _, st = Open3.capture3('git', '-C', repo, 'rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{u}')
      return nil unless st.success?
      out = out.strip
      out.empty? ? nil : out
    end

    def initialize(repo:, ref:)
      @repo = repo
      @ref = ref
    end

    def latest_versions(project_dir)
      result = {}
      each_version(project_dir) do |topic, version, sha|
        cur = result[topic]
        result[topic] = { version: version, tree: sha } if cur.nil? || version > cur[:version]
      end
      result
    end

    def versions(project_dir, topic)
      list = []
      each_version(project_dir) { |t, v, _| list << v if t == topic }
      list.sort.reverse
    end

    def all_versions(project_dir)
      result = Hash.new { |h, k| h[k] = [] }
      each_version(project_dir) { |topic, version, _| result[topic] << version }
      result.transform_values { |v| v.sort.reverse }.to_h
    end

    def reader(project_dir, topic, version)
      base = "#{project_dir}/findings/#{topic}/v#{version}"
      lambda do |relpath|
        out, _, st = Open3.capture3('git', '-C', @repo, 'show', "#{@ref}:#{base}/#{relpath}")
        st.success? ? out : nil
      end
    end

    private

    def each_version(project_dir)
      prefix = "#{project_dir}/findings/"
      out, _, st = Open3.capture3('git', '-C', @repo, 'ls-tree', '-r', '-d', @ref, '--', prefix)
      return unless st.success?
      out.each_line do |line|
        meta, path = line.chomp.split("\t", 2)
        next unless path
        m = %r{\A#{Regexp.escape(prefix)}(t\d+)/v(\d+)\z}.match(path)
        next unless m
        yield m[1], m[2].to_i, meta.split(' ')[2]
      end
    end
  end
end
