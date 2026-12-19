require 'padrino-core/cli/launcher'

module Padrino
  module Cli
    class Base < Launcher
      desc 'rake', 'Execute rake tasks.'
      method_option :environment, type: :string,  aliases: '-e'
      method_option :list,        type: :string,  aliases: '-T', desc: 'Display the tasks (matching optional PATTERN) with descriptions, then exit.'
      method_option :trace,       type: :boolean, aliases: '-t', desc: 'Turn on invoke/execute tracing, enable full backtrace.'
      def rake(*args)
        prepare :rake
        args << '-T' if options[:list]
        args << options[:list] unless options[:list].nil? || options[:list].to_s == 'list'
        args << '--trace' if options[:trace]
        args << '--verbose' if options[:verbose]
        ARGV.clear
        ARGV.concat(args)
        puts "=> Executing Rake #{ARGV.join(' ')} ..."
        load File.expand_path('rake.rb', __dir__)
        Rake.application.init
        Rake.application.instance_variable_set(:@rakefile, __FILE__)
        load File.expand_path('Rakefile')
        Rake.application.top_level
      end

      desc 'console', "Boots up the Padrino application irb console (alternatively use 'c')."
      map 'c' => :console
      def console(*args)
        prepare :console
        require File.expand_path('../version', __dir__)
        require File.expand_path('config/boot.rb')
        puts "=> Loading #{Padrino.env} console (Padrino v.#{Padrino.version})"
        require File.expand_path('console', __dir__)
        ARGV.clear
        if defined? Pry
          Pry.start
        else
          begin
            require 'irb'
          rescue LoadError => e
            raise unless e.path == 'irb'

            abort "<= padrino console needs irb. Since Ruby 4.0 it is a bundled gem: add gem 'irb' to your Gemfile and run bundle install."
          end
          begin
            require 'irb/completion'
          rescue LoadError
            # do nothing
          end
          IRB.start
        end
      end

      desc 'generate', "Executes the Padrino generator with given options (alternatively use 'gen' or 'g')."
      map %w[gen g] => :generate
      def generate(*args)
        # We try to load the vendored padrino-gen if exist
        padrino_gen_path = File.expand_path('../../../../padrino-gen/lib', __dir__)
        $LOAD_PATH.unshift(padrino_gen_path) if File.directory?(padrino_gen_path) && !$LOAD_PATH.include?(padrino_gen_path)
        require 'padrino-core/command'
        require 'padrino-gen/command'
        ARGV.shift
        ARGV << 'help' if ARGV.empty?
        exit 1 unless Padrino.bin_gen(*ARGV)
      rescue LoadError => e
        raise unless (e.path || e.message[/-- (\S+)\z/, 1]) == 'padrino-gen/command'

        abort "<= padrino g needs padrino-gen. Add gem 'padrino-gen' to your Gemfile and run bundle install, or run: gem install padrino-gen"
      end

      desc 'version', 'Show current Padrino version.'
      map ['-v', '--version'] => :version
      def version
        require 'padrino-core/version'
        puts "Padrino v. #{Padrino.version}"
      end

      desc 'runner', "Run a piece of code in the Padrino application environment (alternatively use 'run' or 'r')."
      map %w[run r] => :runner
      def runner(*args)
        prepare :runner

        code_or_file = args.shift
        abort 'Please specify code or file' if code_or_file.nil?

        require File.expand_path('config/boot.rb')
        Padrino.mounted_apps.each(&:setup_application!)

        if File.exist?(code_or_file)
          # padrino runner executes a user-supplied Ruby file in the app environment
          eval(File.read(code_or_file), nil, code_or_file) # rubocop:disable Security/Eval
        else
          # padrino runner executes a user-supplied Ruby snippet in the app environment
          eval(code_or_file) # rubocop:disable Security/Eval
        end
      end

      protected

      def self.banner(task = nil, *args)
        "padrino #{task.name}"
      end

      def capture(stream)
        begin
          stream = stream.to_s
          # stream names a global ($stdout or $stderr); Ruby can't assign a global by name, hence eval.
          eval "$#{stream} = StringIO.new" # rubocop:disable Security/Eval
          yield
          result = eval("$#{stream}").string # rubocop:disable Security/Eval
        ensure
          eval("$#{stream} = #{stream.upcase}") # rubocop:disable Security/Eval
        end

        result
      end
      alias silence capture
    end
  end
end
