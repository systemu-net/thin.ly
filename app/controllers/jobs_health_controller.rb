# GET /up/jobs (JobsCheck): 200 while background jobs keep up, 503 when
# Sidekiq has stopped running them or a scheduled post is late, so an uptime
# monitor can tell someone. Like /up it needs no sign-in, and it names no one.
# It isn't the load balancer's health check: a stopped Sidekiq shouldn't take
# the website down with it.
class JobsHealthController < ActionController::API
  def show
    result = JobsCheck.call
    no_store
    render json: result, status: result[:status] == "ok" ? :ok : :service_unavailable
  end
end
