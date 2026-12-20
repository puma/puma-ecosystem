# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "net/http"
require "socket"
require "uri"

class SolidQueueShutdownTest < Minitest::Test
  SHUTDOWN_TIMEOUT = 10.0

  def setup
    @root = __dir__
    @tmp_dir = File.join(@root, "tmp")
    @storage_dir = File.join(@root, "storage")
    FileUtils.rm_rf(@tmp_dir)
    FileUtils.rm_rf(@storage_dir)
    FileUtils.mkdir_p(@tmp_dir)
    FileUtils.mkdir_p(@storage_dir)

    prepare_database!

    @port = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
    @state_path = File.join(@tmp_dir, "puma.state")
    @control_sock = File.join(@tmp_dir, "pumactl.sock")
    @marker_path = File.join(@tmp_dir, "job_completed.txt")

    @log_r, @log_w = IO.pipe
    env = {
      "RAILS_ENV" => "production",
      "PORT" => @port.to_s,
      "PUMA_STATE_PATH" => @state_path,
      "PUMA_CONTROL_URL" => "unix://#{@control_sock}",
      "SOLID_QUEUE_IN_PUMA" => "1"
    }

    @pgid_pid = Process.spawn(
      env,
      "bundle", "exec", "puma", "-C", "config/puma.rb",
      chdir: @root,
      pgroup: true,
      out: @log_w,
      err: @log_w
    )
    @log_w.close

    wait_for_server!
  end

  def teardown
    if @pgid_pid
      Process.kill("-KILL", @pgid_pid) rescue nil
      Process.waitpid(@pgid_pid) rescue nil
    end
    @log_r&.close
  end

  def test_solid_queue_plugin_runs_job_and_exits_cleanly_on_pumactl_stop
    # 1. Enqueue a real ActiveJob through Puma and wait for Solid Queue to execute it.
    res = Net::HTTP.post_form(
      URI("http://127.0.0.1:#{@port}/enqueue"),
      "marker" => @marker_path
    )
    assert_equal "200", res.code, "Expected 200 from /enqueue, got #{res.code}: #{res.body}"

    wait_until(20.0, "Solid Queue job did not execute") { File.exist?(@marker_path) }
    puts "Job completed: #{File.read(@marker_path).strip}"

    # 2. Capture process group members before shutdown (master + 2 workers + solid_queue supervisor/worker).
    before_pids = process_group_pids(@pgid_pid)
    assert_operator before_pids.length, :>=, 3,
                    "Expected Puma master + workers + Solid Queue processes, found PIDs: #{before_pids.inspect}"

    # 3. Trigger graceful shutdown via pumactl stop and measure time until the entire process group exits.
    stop_start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ok = system("bundle", "exec", "pumactl", "-S", @state_path, "stop", chdir: @root)
    assert ok, "pumactl stop failed"

    master_exited = false
    deadline = stop_start + SHUTDOWN_TIMEOUT
    loop do
      unless master_exited
        master_exited = !Process.waitpid(@pgid_pid, Process::WNOHANG).nil?
      end
      remaining = process_group_pids(@pgid_pid)
      break if master_exited && remaining.empty?

      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        ps_dump = `ps -o pid,ppid,pgid,stat,command -p #{remaining.join(',')} 2>&1` unless remaining.empty?
        flunk "Puma/Solid Queue did not exit within #{SHUTDOWN_TIMEOUT}s after pumactl stop.\n" \
              "master_exited=#{master_exited}, remaining_pids=#{remaining.inspect}\n#{ps_dump}\n" \
              "Logs:\n#{read_available_logs}"
      end
      sleep 0.05
    end

    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - stop_start
    puts format("Puma + Solid Queue process group (%d procs) exited cleanly in %.3fs", before_pids.length, elapsed)
  end

  private

  def prepare_database!
    script = <<~RUBY
      ENV["RAILS_ENV"] = "production"
      require_relative "config/application"
      schema_path = SolidQueue::Engine.root.join("lib/generators/solid_queue/install/templates/db/queue_schema.rb")
      ActiveRecord::Base.establish_connection(:queue)
      load schema_path
    RUBY
    ok = system("bundle", "exec", "ruby", "-e", script, chdir: @root)
    raise "Failed to load Solid Queue schema" unless ok
  end

  def wait_for_server!
    wait_until(25.0, "Puma server did not become ready on port #{@port}") do
      if Process.waitpid(@pgid_pid, Process::WNOHANG)
        raise "Puma exited prematurely:\n#{@log_r.read}"
      end
      begin
        res = Net::HTTP.get_response(URI("http://127.0.0.1:#{@port}/up"))
        res.code == "200" && File.exist?(@state_path)
      rescue Errno::ECONNREFUSED, Errno::ECONNRESET, EOFError
        false
      end
    end
  end

  def wait_until(timeout, message)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      return if yield
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        raise "#{message}\nLogs:\n#{read_available_logs}"
      end
      sleep 0.1
    end
  end

  def process_group_pids(pgid)
    out = `ps -eo pid=,pgid= 2>/dev/null`
    out.lines.filter_map do |line|
      pid, p = line.strip.split.map(&:to_i)
      pid if p == pgid && pid > 0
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
