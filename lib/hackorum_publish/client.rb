require 'json'
require 'net/http'
require 'uri'

module HackorumPublish
  class Error < StandardError
    attr_reader :status, :code

    def initialize(status, code = nil, message = nil)
      @status = status
      @code = code
      super(message || "hackorum http #{status}#{code ? " #{code}" : ''}")
    end

    def transient?
      status == 0 || status == 429 || status >= 500
    end

    def auth?
      [401, 403].include?(status)
    end
  end

  class Client
    Response = Struct.new(:body, :redirected)

    MAX_RETRY_AFTER = 60

    def initialize(api:, token: nil, http: nil, min_interval: 0, sleep: ->(s) { Kernel.sleep(s) })
      @api = api
      @token = token
      @http = http || method(:net_http)
      @min_interval = min_interval
      @sleep = sleep
      @last_get = nil
    end

    def get(path, params = {})
      uri = URI("#{@api}#{path}")
      uri.query = URI.encode_www_form(params) unless params.empty?
      throttle
      redirected = false
      retried = false
      hops = 0
      loop do
        status, headers, body = request('GET', uri, { 'Accept' => 'application/json' }, nil)
        headers = headers.transform_keys { |k| k.to_s.downcase }
        if [301, 302].include?(status) && headers['location'] && hops < 1
          uri = URI.join(uri.to_s, headers['location'])
          redirected = true
          hops += 1
          next
        end
        if status == 429 && !retried
          retried = true
          @sleep.call([headers['retry-after'].to_i, MAX_RETRY_AFTER].min)
          next
        end
        parsed = parse(status, body)
        raise Error.new(0, 'bad_json') unless parsed.is_a?(Hash)

        return Response.new(parsed, redirected)
      end
    ensure
      @last_get = now
    end

    def put_review(payload)
      raise Error.new(401, 'no_token') if @token.to_s.empty?

      uri = URI("#{@api}/agentic_reviews")
      headers = { 'Authorization' => "Bearer #{@token}", 'Content-Type' => 'application/json',
                  'Accept' => 'application/json' }
      status, _h, body = request('PUT', uri, headers, JSON.generate(payload))
      parse(status, body)
      status
    end

    private

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def throttle
      return unless @last_get && @min_interval.to_f > 0

      wait = @min_interval - (now - @last_get)
      @sleep.call(wait) if wait > 0
    end

    def request(method, uri, headers, body)
      @http.call(method, uri, headers, body)
    rescue Error
      raise
    rescue StandardError => e
      raise Error.new(0, nil, "hackorum request failed: #{e.message}")
    end

    def parse(status, body)
      parsed = begin
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        nil
      end
      return parsed if status.between?(200, 299)

      code = parsed.is_a?(Hash) && parsed['error'].is_a?(Hash) ? parsed['error']['code'] : nil
      raise Error.new(status, code)
    end

    def net_http(method, uri, headers, body)
      req = Net::HTTP.const_get(method.capitalize).new(uri.request_uri, headers)
      req.body = body if body
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                            open_timeout: 15, read_timeout: 60) { |h| h.request(req) }
      [res.code.to_i, res.to_hash.transform_values(&:first), res.body]
    end
  end
end
