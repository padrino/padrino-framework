module Padrino
  ##
  # The turns that requests and reloads take: requests run together, a reload runs alone.
  #
  module Reloader
    # Requests and reloads take turns through this gate (see #serve and #exclusively).
    @gate = Mutex.new
    @gate_changed = ConditionVariable.new
    @readers = 0
    @writers_waiting = 0
    @writing = false
    # Counts the reloads done, so the requests that saw the same changes reload them once.
    @generation = 0
    @max_wait = 3
    # The process the gate's state belongs to: a forked child starts with its own (see #at_gate).
    @gate_pid = Process.pid
    # Thread variables, which every fiber of a thread shares (on JRuby too, where each fiber has
    # its own Thread.current): the number of requests the thread is serving (nested calls, or
    # fibers), the number of its reloads waiting for their turn, and whether one of them runs.
    # A thread counts in @readers while it serves and neither reloads nor waits to.
    SERVING = :padrino_reloader_serving
    WAITING = :padrino_reloader_waiting
    RELOADING = :padrino_reloader_reloading
    # The number of these that one fiber serves, each inside the one before, in a variable of the fiber.
    DEPTH = :padrino_reloader_depth
    private_constant :SERVING, :WAITING, :RELOADING, :DEPTH
    # What code can raise that doesn't load, +abort+ and endless recursion too: not what interrupts a thread.
    # JRuby 10 raises Java's own error for the recursion.
    FAILURES = [StandardError, ScriptError, SecurityError, SystemStackError, SystemExit,
                *(Java::JavaLang::StackOverflowError if RUBY_ENGINE == 'jruby')].freeze
    private_constant :FAILURES

    ##
    # How long, in seconds, a reload waits for the requests in progress to finish (3 by default).
    # Past it, the reload goes ahead and logs a warning: a request paused in a debugger, or one
    # that waits for another request (calling its own server, say), can't hold up the server,
    # but the requests still running can see the reload in progress. +nil+ or +Float::INFINITY+
    # waits as long as it takes.
    #
    attr_reader :max_wait

    def max_wait=(seconds)
      unless seconds.nil? || (seconds.is_a?(Numeric) && seconds.real? && !seconds.to_f.nan? && seconds >= 0)
        raise ArgumentError, "Padrino::Reloader.max_wait must be a non-negative number of seconds or nil, not #{seconds.inspect}"
      end
      @max_wait = seconds
    end

    ##
    # Runs the block as a request: requests run together, but not while a reload runs. A request
    # that arrives during a reload, or while one waits to start, waits for it. A call nested in
    # a request or a reload, from any fiber of its thread, runs at once.
    #
    # ceiling: turns belong to threads, so under a fiber scheduler (one thread serving several
    # requests) a reload started by one of its requests doesn't wait for the others, and the
    # thread's requests don't wait for it. While one of its fibers reloads, a reload from another
    # runs at once, alongside it; one that was already waiting for the turn still waits, and
    # skips the changes reloaded meanwhile. Upgrade path: tell the reloading fiber apart from the
    # thread's others (Fiber storage, Ruby 3.2+), still letting the fibers nested in a reload run.
    #
    def serve(&block)
      thread = Thread.current
      # Interrupts (Thread#raise, Timeout) wait until the turn is taken or given back.
      Thread.handle_interrupt(Object => :never) do
        take_serving_turn(thread)
        begin
          Thread.handle_interrupt(Object => :immediate, &block)
        ensure
          give_serving_turn(thread)
        end
      end
    end

    ##
    # Runs the block alone, if the code changed: once the requests in progress have finished, or
    # max_wait seconds have passed. If it fails, the code counts as changed, for the next request
    # to go on with what is left of the reload. Called from a request, the request gives up its turn while it
    # waits and takes it back afterwards. Returns without running the block if another thread
    # reloaded the changes meanwhile, so one edit causes one reload. With +always+ it runs the block in any case.
    #
    def exclusively(always: false, &block)
      generation = @generation unless always
      return unless always || changed?
      thread = Thread.current
      if thread.thread_variable_get(RELOADING)
        yield
        return true
      end
      Thread.handle_interrupt(Object => :never) do
        in_progress = wait_for_exclusive_turn(thread, generation)
        return unless in_progress
        @loading = nil # what a reload left that was interrupted, even in an ensure
        loading_files.clear
        files_to_load.clear
        reloaded = @unfinished = false # a reload that an after_load block calls finds nothing to do
        @error = nil
        begin
          @overlapping = in_progress.positive?
          warn_about_requests_in_progress(in_progress) if @overlapping
          Thread.handle_interrupt(Object => :immediate, &block)
          reloaded = true
        rescue *FAILURES => e
          @error = e
          raise
        ensure
          @unfinished = !reloaded
          @looked_at = nil unless reloaded # also of a thread or a console, which can be killed
          end_exclusive_turn(thread, reloaded)
        end
      end
    end

    private

    ##
    # Waits while a reload runs or waits to start, so a busy server can't keep a reload waiting,
    # unless the thread already holds a turn.
    #
    # ceiling: requests wait for a running reload without a time limit, so an after_load block
    # that requests the app's own server and waits for the answer waits forever. Upgrade path:
    # bound that wait too.
    #
    def take_serving_turn(thread)
      at_gate do
        unless thread.thread_variable_get(SERVING) || thread.thread_variable_get(RELOADING)
          wait_at_gate while @writing || @writers_waiting.positive?
        end
        change_turn(thread, SERVING, thread.thread_variable_get(SERVING).to_i + 1)
        Thread.current[DEPTH] = Thread.current[DEPTH].to_i + 1
      end
    end

    ##
    # Tells if the request is part of another one: not of one that its thread serves beside it, as with Falcon.
    #
    def nested_turn?
      Thread.current[DEPTH] > 1
    end

    def give_serving_turn(thread)
      at_gate do
        serving = thread.thread_variable_get(SERVING) - 1
        change_turn(thread, SERVING, (serving if serving.positive?))
        Thread.current[DEPTH] -= 1
        @gate_changed.broadcast if @readers.zero?
      end
    end

    ##
    # Waits until no request or other reload runs, or max_wait seconds have passed while only
    # requests run, then marks a reload as running and returns the number of requests still in
    # progress. Returns nil if another reload than the one of that generation ends meanwhile, once no
    # reload runs; without a generation it waits for the turn. The thread gives up its own turn while it waits.
    #
    def wait_for_exclusive_turn(thread, generation)
      at_gate do
        change_turn(thread, WAITING, thread.thread_variable_get(WAITING).to_i + 1)
        @writers_waiting += 1
        taken = false
        begin
          limit = max_wait
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + limit if limit&.finite?
          until generation && @generation != generation
            left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC) if deadline
            break taken = true unless @writing || (@readers.positive? && (left.nil? || left.positive?))
            # ConditionVariable#wait refuses a timeout past Time's range; the loop checks again on waking.
            wait_at_gate(@writing || left.nil? ? nil : [left, 3600].min)
          end
          if taken
            @writing = true
            change_turn(thread, RELOADING, true)
          else
            # A newer reload may have started: the thread's request mustn't run during it.
            wait_at_gate while @writing
          end
          @readers if taken
        ensure
          @writers_waiting -= 1
          waiting = thread.thread_variable_get(WAITING) - 1
          change_turn(thread, WAITING, (waiting if waiting.positive?))
          @gate_changed.broadcast
        end
      end
    end

    def end_exclusive_turn(thread, reloaded)
      at_gate do
        @writing = false
        @generation += 1 if reloaded
        change_turn(thread, RELOADING, nil)
        @gate_changed.broadcast
      end
    end

    ##
    # Runs the block holding @gate. In a process forked since the gate was last used, the turns
    # of the threads that didn't survive the fork are dropped first, keeping those of the thread
    # that forked, which is the child's main thread.
    #
    def at_gate
      @gate.synchronize do
        unless @gate_pid == Process.pid
          @gate_pid = Process.pid
          forker = Thread.main
          if @writing && !forker.thread_variable_get(RELOADING) # the thread of that reload is gone
            @unfinished = true
            @looked_at = nil
          end
          @readers = serving?(forker) ? 1 : 0
          @writers_waiting = forker.thread_variable_get(WAITING).to_i
          @writing = forker.thread_variable_get(RELOADING) || false
        end
        yield
      end
    end

    ##
    # Waits for the gate to change, at most timeout seconds. Called holding @gate, with
    # interrupts deferred: they may stop the wait, before the caller changes anything.
    #
    def wait_at_gate(timeout = nil)
      Thread.handle_interrupt(Object => :immediate) { @gate_changed.wait(@gate, timeout) }
    end

    ##
    # Sets one of the thread's turn variables, keeping @readers in step. Called holding @gate.
    #
    def change_turn(thread, key, value)
      counted = serving?(thread)
      thread.thread_variable_set(key, value)
      @readers += (serving?(thread) ? 1 : 0) - (counted ? 1 : 0)
    end

    # Whether the thread runs a request now, and not a reload that it started.
    def serving?(thread = Thread.current)
      thread.thread_variable_get(SERVING) && !thread.thread_variable_get(WAITING) &&
        !thread.thread_variable_get(RELOADING)
    end

    # Whether this thread runs a reload now.
    def reloading?
      Thread.current.thread_variable_get(RELOADING)
    end

    def warn_about_requests_in_progress(count)
      logger.warn "Reloading the code after waiting #{max_wait}s (Padrino::Reloader.max_wait) for the " \
                  "requests in progress to finish; #{count} still running"
    end
  end
end
