OmniAuth.config.logger = Rails.logger
OmniAuth.config.allowed_request_methods = [:post]
OmniAuth.config.on_failure = proc do |env|
  error_type = env['omniauth.error.type']
  error = env['omniauth.error']
  strategy = env['omniauth.error.strategy']
  Rails.logger.error "[OmniAuth Failure] type=#{error_type} strategy=#{strategy&.name} error=#{error&.message}"
  Rack::Response.new(
    ['<html><body><script>window.location.href="/users/oauth_failure";</script></body></html>'],
    302,
    {'Location' => '/users/oauth_failure', 'Content-Type' => 'text/html'}
  ).finish
end