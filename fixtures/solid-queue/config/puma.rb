# frozen_string_literal: true

port = ENV.fetch("PORT", "3000")
bind "tcp://127.0.0.1:#{port}"

workers 2
threads 2, 2

state_path ENV.fetch("PUMA_STATE_PATH", "tmp/puma.state")
control_url = ENV.fetch("PUMA_CONTROL_URL", "unix://tmp/pumactl.sock")
activate_control_app control_url, no_token: true

plugin :solid_queue
