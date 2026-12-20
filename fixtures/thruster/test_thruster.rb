# frozen_string_literal: true

require "minitest/autorun"
require "net/http"
require "socket"
require "zlib"
require "stringio"

class ThrusterPumaIntegrationTest < Minitest::Test
  def self.find_free_port
    TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
  end

  def setup
    @http_port = self.class.find_free_port
    @target_port = self.class.find_free_port
    @thruster_bin = File.expand_path("thruster", __dir__)
    raise "Thruster binary not found at #{@thruster_bin}" unless File.executable?(@thruster_bin)

    @log_r, @log_w = IO.pipe
    env = {
      "HTTP_PORT" => @http_port.to_s,
      "TARGET_PORT" => @target_port.to_s,
      "X_SENDFILE_ENABLED" => "1",
      "DEBUG" => "1"
    }

    @pid = Process.spawn(
      env,
      @thruster_bin,
      "bundle", "exec", "puma",
      "-b", "tcp://127.0.0.1:#{@target_port}",
      "-t", "2:4",
      "config.ru",
      chdir: __dir__,
      out: @log_w,
      err: @log_w
    )
    @log_w.close
    wait_for_ready!
  end

  def teardown
    if @pid
      Process.kill("TERM", @pid) rescue nil
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      loop do
        break if Process.waitpid(@pid, Process::WNOHANG)
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          Process.kill("KILL", @pid) rescue nil
          Process.waitpid(@pid) rescue nil
          break
        end
        sleep 0.1
      end
    end
    @log_r&.close
  end

  def test_http_framing_keepalive_streaming_and_proxy_features
    Net::HTTP.start("127.0.0.1", @http_port, keep_alive_timeout: 10) do |http|
      # 1. Basic GET with Content-Length over persistent connection
      res = http.get("/hello")
      assert_equal "200", res.code
      assert_equal "hello from puma", res.body

      # 2. POST echo over same keep-alive connection
      payload = "puma-request-body-" * 200
      res = http.post("/echo", payload, "Content-Type" => "text/plain")
      assert_equal "200", res.code
      assert_equal payload, res.body

      # 3. Chunked streaming response (no Content-Length from app)
      res = http.get("/stream")
      assert_equal "200", res.code
      assert_equal "chunk-0\nchunk-1\nchunk-2\n", res.body

      # 4. Large compressible response with Accept-Encoding: gzip
      req = Net::HTTP::Get.new("/large")
      req["Accept-Encoding"] = "gzip"
      res = http.request(req)
      assert_equal "200", res.code
      body = if res["content-encoding"] == "gzip"
               Zlib::GzipReader.new(StringIO.new(res.body)).read
             else
               res.body
             end
      assert_equal("puma-thruster-compression-check " * 1024, body)

      # 5. X-Sendfile served by Thruster
      res = http.get("/sendfile")
      assert_equal "200", res.code
      assert_equal "hello from x-sendfile via thruster and puma\n", res.body

      # 6. Multi-value Set-Cookie and custom headers
      res = http.get("/headers")
      assert_equal "200", res.code
      assert_equal "puma-ecosystem", res["x-custom-header"]
      assert_equal ["a=1; Path=/", "b=2; Path=/"], res.get_fields("set-cookie")

      # 7. 204 No Content must not hang or carry a body
      res = http.get("/status/204")
      assert_equal "204", res.code
      assert_nil res.body

      # 8. 500 error propagation
      res = http.get("/error")
      assert_equal "500", res.code
      assert_equal "internal error", res.body
    end
  end

  private

  def wait_for_ready!
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    loop do
      begin
        res = Net::HTTP.get_response(URI("http://127.0.0.1:#{@http_port}/up"))
        return if res.code == "200"
      rescue Errno::ECONNREFUSED, Errno::ECONNRESET, EOFError
        # keep waiting
      end

      if Process.waitpid(@pid, Process::WNOHANG)
        logs = @log_r.read
        raise "Thruster/Puma exited prematurely:\n#{logs}"
      end

      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        logs = read_available_logs
        raise "Timed out waiting for Thruster on port #{@http_port}. Logs:\n#{logs}"
      end
      sleep 0.1
    end
  end

  def read_available_logs
    out = +""
    loop do
      out << @log_r.read_nonblock(4096)
    rescue IO::WaitReadable, EOFError
      break
    end
    out
  end
end
