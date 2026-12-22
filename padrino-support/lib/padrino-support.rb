##
# This file loads certain extensions required by Padrino.
#
require 'padrino-support/colorizer'
require 'padrino-support/file_set'
require 'padrino-support/utils'

# padrino-helpers requires this again once it has loaded I18n.
require 'padrino-support/locale' if defined?(I18n)
