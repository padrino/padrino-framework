# Loaded by the autoload in file_set.rb the first time the top-level FileSet is referenced.
require 'rbconfig'
require 'padrino-support/utils'

# Defined before warning, so a Warning.warn that raises (warnings as errors) leaves it defined.
FileSet = Padrino::FileSet unless Object.const_defined?(:FileSet, false)

# The frames before the reference are require and its wrappers (RubyGems, Bundler, Bootsnap,
# Zeitwerk, ActiveSupport's load_dependency...).
wrappers = %w[require require_relative load_dependency require_with_bootsnap_lpc]
ruby_lib = RbConfig::CONFIG['rubylibdir']
internal_prefixes = ['<internal:', 'uri:classloader:', ruby_lib].compact
reference = caller_locations.find do |location|
  location.path && !wrappers.include?(location.base_label) &&
    internal_prefixes.none? { |prefix| location.path.start_with?(prefix) }
end

Padrino::Utils.warn_deprecated('The top-level FileSet constant', 'Use Padrino::FileSet instead', reference)
