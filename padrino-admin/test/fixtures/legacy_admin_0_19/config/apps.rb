##
# This file mounts each app in the Padrino project to a specified sub-uri.
# You can mount additional applications using any of these commands below:
#
#   Padrino.mount('blog').to('/blog')
#   Padrino.mount('blog', app_class: 'BlogApp').to('/blog')
#   Padrino.mount('blog', app_file: 'path/to/blog/app.rb').to('/blog')
#
# You can also map apps to a specified host:
#
#   Padrino.mount('Admin').host('admin.example.org')
#   Padrino.mount('WebSite').host(/.*\.?example.org/)
#   Padrino.mount('Foo').to('/foo').host('bar.example.org')
#
# Note 1: Mounted apps (by default) should be placed into the project root at '/app_name'.
# Note 2: If you use the host matching remember to respect the order of the rules.
#
# By default, this file mounts the primary app which was generated with this project.
# However, the mounted app can be modified as needed:
#
#   Padrino.mount('AppName', app_file: 'path/to/file', app_class: 'BlogApp').to('/')
#

##
# Setup global project settings for your apps. These settings are inherited by every subapp. You can
# override these settings in the subapps as needed.
#
Padrino.configure_apps do
  # enable :sessions
  # The session secret comes from SESSION_SECRET (64 characters or more; `padrino rake secret`
  # prints one; a shorter value makes every request fail). The generated value below is only
  # a fallback, so set it in production.
  set :session_secret, ENV.fetch('SESSION_SECRET') { 'b75aa613f80bfda16e3eeb4663df938dffa4e335852ce525ce3807af1f2aaf02' }
  set :protection, except: :path_traversal
  # CSRF protection is off in the test environment so test requests don't need a
  # token. To test it, `enable :protect_from_csrf` in an app.
  set :protect_from_csrf, Padrino.env != :test
end

# Mounts the core application for this project

Padrino.mount('Legacy::Admin', app_file: Padrino.root('admin/app.rb')).to('/admin')
Padrino.mount('Legacy::App', app_file: Padrino.root('app/app.rb')).to('/')
