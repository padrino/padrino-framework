# A minimal fiber scheduler, so that one thread serves several requests at once, as Falcon does.
# It resumes the thread's fibers in turn, each when what it waits for (a Mutex, ConditionVariable
# or Queue) wakes it, from any thread. Ruby only resumes them from #run_until.
class ServingFiberScheduler
  def initialize
    @ready = Thread::Queue.new
    @sleeping = {}
  end

  def fiber(&block)
    fiber = Fiber.new(blocking: false, &block)
    fiber.resume
    fiber
  end

  def block(_blocker, timeout = nil)
    wake_after(timeout)
    Fiber.yield
  end

  def unblock(_blocker, fiber)
    @ready << fiber
  end

  # Where a fiber waits on a ConditionVariable, as at Padrino::Reloader's gate.
  def kernel_sleep(duration = nil)
    wake_after(duration)
    @sleeping[Fiber.current] = true
    Fiber.yield
  ensure
    @sleeping.delete(Fiber.current)
  end

  def io_wait(*)
    raise NotImplementedError
  end

  # Ruby 4.1 won't take a scheduler without it.
  def fiber_interrupt(*)
    raise NotImplementedError
  end

  def close; end

  def sleeping?(fiber)
    @sleeping.key?(fiber)
  end

  # Resumes the fibers as they wake, until the block returns true.
  def run_until
    until yield
      fiber = @ready.pop
      fiber.resume if fiber.alive?
    end
  end

  private

  def wake_after(timeout)
    fiber = Fiber.current
    return unless timeout

    Thread.new do
      sleep(timeout)
      @ready << fiber
    end
  end
end
