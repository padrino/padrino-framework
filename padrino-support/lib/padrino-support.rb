##
# This file loads certain extensions required by Padrino.
#
require 'padrino-support/colorizer'
require 'padrino-support/file_set'
require 'padrino-support/utils'

if ENV['AS_VERSION']
  # require ActiveSupport features for tests or legacy projects
  require 'active_support/core_ext/string/output_safety'      # SafeBuffer and html_safe
  require 'active_support/core_ext/object/blank'              # present?
  require 'active_support/core_ext/hash/keys'                 # symbolize_keys
  require 'active_support/core_ext/hash/indifferent_access'   # params[:foo]
  require 'active_support/core_ext/hash/reverse_merge'        # reverse_merge
  require 'active_support/core_ext/module/aliasing'           # alias_method_chain
  require 'active_support/core_ext/array/extract_options'     # Array#extract_options!
  require 'active_support/core_ext/hash/slice'                # slice
  begin
    require 'active_support/core_ext/object/deep_dup' # AS 4.1
  rescue LoadError
    require 'active_support/core_ext/hash/deep_dup' # AS >= 3.1
  end
  Padrino::Utils.warn_deprecated('Loading ActiveSupport extensions through AS_VERSION', 'Require the ones your app uses before Padrino instead')
end

# padrino-helpers requires this again once it has loaded I18n.
require 'padrino-support/locale' if defined?(I18n)
