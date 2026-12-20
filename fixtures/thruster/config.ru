# frozen_string_literal: true

SENDFILE_FIXTURE = File.expand_path("sendfile_payload.txt", __dir__)
File.write(SENDFILE_FIXTURE, "hello from x-sendfile via thruster and puma\n") unless File.exist?(SENDFILE_FIXTURE)

app = lambda do |env|
  case env["PATH_INFO"]
  when "/up", "/hello"
    body = "hello from puma"
    [200, { "content-type" => "text/plain", "content-length" => body.bytesize.to_s }, [body]]
  when "/echo"
    input = env["rack.input"].read
    [200, { "content-type" => "text/plain", "content-length" => input.bytesize.to_s }, [input]]
  when "/stream"
    stream = Enumerator.new do |y|
      3.times do |i|
        y << "chunk-#{i}\n"
        sleep 0.05
      end
    end
    [200, { "content-type" => "text/plain" }, stream]
  when "/large"
    body = ("puma-thruster-compression-check " * 1024)
    [200, { "content-type" => "text/plain", "content-length" => body.bytesize.to_s }, [body]]
  when "/sendfile"
    [200, { "content-type" => "text/plain", "x-sendfile" => SENDFILE_FIXTURE }, []]
  when "/headers"
    [
      200,
      {
        "content-type" => "text/plain",
        "x-custom-header" => "puma-ecosystem",
        "set-cookie" => ["a=1; Path=/", "b=2; Path=/"]
      },
      ["ok"]
    ]
  when "/status/204"
    [204, {}, []]
  when "/error"
    [500, { "content-type" => "text/plain" }, ["internal error"]]
  else
    [404, { "content-type" => "text/plain" }, ["not found"]]
  end
end

run app
