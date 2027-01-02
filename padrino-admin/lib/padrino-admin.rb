require 'padrino-core'
require 'padrino-helpers'
require 'padrino-cache'

Padrino::FileSet.glob_require('padrino-admin/*.rb', __FILE__)
Padrino::FileSet.glob_require('padrino-admin/{helpers,utils}/*.rb', __FILE__)

module Padrino
  ##
  # Padrino::Admin is beautiful Ajax Admin, with these features:
  #
  # Orm Agnostic:: Adapters for activerecord, sequel and mongoid
  # Authentication:: Support for Account authentication, Account Permission management
  # Scaffold:: You can simply create a new "admin interface" simply providing a Model
  # Ajax Uploads:: You can upload file, manage them and attach them to any model in a quick and simple way (coming soon)
  #
  module Admin
    LOCALE_FILES = Dir["#{__dir__}/padrino-admin/locale/**/*.yml"].sort.freeze

    class << self
      def registered(app)
        # Put Padrino::Admin's locales ahead of project and app locales so application translations win.
        missing = LOCALE_FILES - I18n.load_path.flatten
        I18n.load_path = missing + I18n.load_path unless missing.empty?
      end
      alias included registered

      ##
      # Whether +error+, raised looking up the constant +name+, says that constant (or one of its
      # namespaces) is not defined, rather than coming from the code that defining it ran. The
      # error must name a segment of +name+ and have been raised on that segment's parent, so a
      # model whose body references another constant with the same short name isn't "missing".
      #
      def missing_constant?(error, name)
        Padrino::Auth.missing_constant?(error, name)
      end
    end
  end
end

##
# The admin generators (g admin, g admin_page). padrino-admin doesn't load padrino-gen, so apps don't get its
# String extensions at runtime: whichever of the two loads second adds these to padrino-gen's load paths.
#
Padrino::Admin::GENERATORS = Dir["#{__dir__}/padrino-admin/generators/{actions,keep_files,orm,page_model,admin_app,admin_page}.rb"].freeze
Padrino::Generators.load_paths << Padrino::Admin::GENERATORS if defined?(Padrino::Generators)
