require 'monitor'

module Padrino
  ##
  # The part of the reloader that requests go through: what a server holds (Front), then the middleware in
  # the stack of each application (Rack). The first of them to be called looks for changes and reloads them,
  # not the others: a request goes on with the classes that it came in with.
  #
  module Reloader
    ##
    # Requests look for changes at most once in this many seconds.
    COOLDOWN = 1

    ##
    # Runs the block as a request, in turn with reloads (see #serve), after reloading the code if it changed.
    #
    # ceiling: the turn ends when the block returns, so a streamed body (Sinatra's +stream+) runs outside it;
    # keeping it until the body closes would let one open stream hold off reloads.
    #
    # @private
    def request(cooldown = COOLDOWN)
      serve do
        by_code = reloading? || (@steady_files.nil? && loading_code?)
        beside = !by_code && @steady_files.nil? && starting?
        visit = !by_code && !beside
        record_start if visit && !@started_with
        looked_at = @looked_at # another thread can clear it
        reload_changes unless cooldown.nil? || nested_turn? || (looked_at && Time.now < looked_at + cooldown)
        record_start if visit && !@started_with # a reload starts over
        ahead = project_features unless visit
        begin
          yield
        ensure
          ahead ? record_requested_by_code(ahead, beside: beside) : record_requested
        end
      rescue *FAILURES => e # of a middleware or a Rack application, which don't record it
        check(e)
        raise
      end
    end

    ##
    # Raises the error of the last reload, if it failed, for the application to show.
    #
    # @private
    def raise_error
      raise @error if @error
    end

    ##
    # Answers with the page of that error in development, where no application shows it: some servers stop for good
    # when a syntax error reaches them.
    #
    # @private
    def show_error(env)
      raise_error unless Padrino.env == :development
      ShowExceptions.new(->(_) { raise_error }).call(env)
    end

    # The label of a file's own code in a backtrace, and the method of Rack::Builder that runs a config.ru.
    FILE_LINE = /\A(?<file>.+?):\d+:in [`'](?:<top \(required\)>|<main>)'/.freeze
    RACKUP = /new_from_string'\z/.freeze
    private_constant :FILE_LINE, :RACKUP

    ##
    # Has the next request load the code again, as a restart would, if the error of this one stopped a file of the project
    # halfway: Ruby keeps what that had defined, and the next try would run on top of it. Or if the last reload left out
    # a file that one which stays may need.
    #
    # @private
    def check(error)
      return if error.nil? || failed? || !enabled?
      lines = error.backtrace.to_a.take_while { |line| !line.start_with?(__FILE__) }
      files = project_files_in(lines) - $LOADED_FEATURES
      files.reject! { |file| left_alone?(file) || !file.end_with?('.rb') } # ERB gives the code of a template the same label
      return if files.empty? && (left_out.empty? || !error.is_a?(NameError)) # or it needs one that didn't load (see #load_borrowed)
      RECORDS.synchronize do
        requested_files.merge(files)
        borrow(files) if borrowed_files.any? # maybe with a part of it, which had loaded
      end
      @unfinished = true
      @looked_at = nil
    end

    ##
    # @private
    def failed?
      !@error.nil?
    end

    ##
    # Has the applications show this error, of what a reload left to the request, until the next one tries again.
    #
    # @private
    def failed_with(error)
      @unfinished = true
      @error = error
    end

    ##
    # The class that has the name of the application now, since a reload replaces it: nil if none does, and the
    # application itself if it has no name.
    #
    # @private
    def current(app)
      name = constant_name(app) if app.is_a?(::Module)
      return app if name.nil? || name.start_with?('#<') # as in a module without a name
      ::Object.const_get(name) if ::Object.const_defined?(name)
    end

    ##
    # This class acts as a Rack middleware to be added to the application stack. It reloads the code that
    # changed, at most once in the given seconds, and raises the error of a reload that failed.
    #
    class Rack
      def initialize(app, cooldown = COOLDOWN)
        @app = app
        @cooldown = cooldown
      end

      def call(env)
        Reloader.request(@cooldown) do
          Reloader.raise_error
          @app.call(env)
        end
      end
    end

    ##
    # What a server holds while reloading is enabled, from Padrino.application or an application's +new+: it
    # calls what the block builds, and builds that again after each reload, with the new classes. What +wrap+ puts
    # around it, the middleware of Padrino.use, can need a class that is gone while the code is broken: then this shows
    # the error of the code, and no application answers, as the middleware can be what refuses a request. Other errors
    # of the middleware stay its own.
    #
    # @private
    class Front
      def initialize(reloads: true, wrap: :itself.to_proc, &build)
        @cooldown = COOLDOWN if reloads
        @wrap = wrap
        @build = build
        @lock = Monitor.new
        Reloader.set_up { rebuild }
      end

      def call(env)
        Reloader.request(@cooldown) do
          @lock.synchronize { rebuild } unless @loads == Reloader.loads || Reloader.failed?
          return Reloader.show_error(env) if @wrapped.nil? && Reloader.failed?
          begin
            @wrapped.call(env)
          rescue NameError, ScriptError
            raise unless Reloader.failed?
            Reloader.show_error(env)
          ensure
            Reloader.check(env['sinatra.error'])
          end
        end
      end

      # Rack::Builder#freeze_app freezes what it runs, and this has to change.
      def freeze
        self
      end

      # What the block built last.
      attr_reader :app

      private

      def rebuild
        return if @loads == Reloader.loads # another request did
        loads = Reloader.loads
        @app = @build.call
        @wrapped = @wrap.call(->(env) { @app.call(env) })
        @loads = loads
      rescue *FAILURES => e # of a middleware, say
        # As the server starts. But it can start a new thread for one that such an error ended: each request shows it then.
        raise if @wrapped.nil? && !Reloader.failed?
        Reloader.failed_with(e)
      end
    end

    ##
    # What an application's +new+ returns, as Sinatra's, but with the settings and helpers of the class that answers.
    #
    # @private
    class Wrapper < Sinatra::Wrapper
      def settings
        helpers.settings
      end

      def helpers
        @stack.app&.helpers || super
      end
    end

    private

    ##
    # Tells if a file that the server starts with makes this request, as config/boot.rb does in a hook or below
    # Padrino.load! to warm up. The script that runs the server is no such file.
    #
    def loading_code?
      (project_files_in(caller) - source_paths([$PROGRAM_NAME]).to_a).any?
    end

    ##
    # Tells if the server still runs config.ru or the file that called Padrino.load!, around this request or beside it.
    #
    def starting?
      lines = Thread.main.backtrace.to_a
      lines.any?(RACKUP) || (project_files_in(lines) & start_files.to_a - source_paths([$PROGRAM_NAME]).to_a).any?
    end

    def start_files
      source_paths([File.expand_path(Padrino.called_from)])
    end

    # The files of the project whose own code the lines of a backtrace name.
    def project_files_in(lines)
      lines.filter_map { |line| line[FILE_LINE, :file] }.map { |file| File.expand_path(file) }.grep(project_file_pattern)
    end

    # When it is interrupted, the next request looks again at once.
    def reload_changes
      record_requested # what a streamed answer or a thread loaded after its request
      Padrino.reload!
      @looked_at = Time.now
    rescue *FAILURES => e
      raise unless e.equal?(@error) # such as a timeout while another request's reload ran
      @looked_at = Time.now
    end
  end
end
