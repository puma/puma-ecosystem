# frozen_string_literal: true

require "rails"
require "active_record/railtie"
require "active_job/railtie"
require "action_controller/railtie"
require "solid_queue"

module SolidQueueFixture
  class Application < Rails::Application
    config.root = File.expand_path("..", __dir__)
    config.eager_load = true
    config.consider_all_requests_local = true
    config.secret_key_base = "puma_ecosystem_solid_queue_fixture_secret_key_base_0123456789"
    config.hosts.clear
    config.active_job.queue_adapter = :solid_queue
    config.solid_queue.connects_to = { database: { writing: :queue } }
    config.logger = Logger.new($stdout)
    config.log_level = :info
  end
end

class MarkerJob < ActiveJob::Base
  queue_as :default

  def perform(marker_path)
    File.write(marker_path, "done pid=#{Process.pid} time=#{Time.now.utc.iso8601}\n")
  end
end

class JobsController < ActionController::API
  def up
    render plain: "ok"
  end

  def enqueue
    marker_path = params.require(:marker)
    MarkerJob.perform_later(marker_path)
    render plain: "enqueued"
  end
end

SolidQueueFixture::Application.initialize!

SolidQueueFixture::Application.routes.draw do
  get "/up", to: "jobs#up"
  post "/enqueue", to: "jobs#enqueue"
end
