module Padrino
  ##
  # When files can't load, one error shows. Some of them only wait for another one, so theirs isn't the one to repair.
  #
  module Reloader
    private

    # The errors of the files that couldn't load, since the load of the project began.
    def failures
      @failures ||= {}
    end

    # Those that nothing brought in since, with those that a reload left out.
    def not_loaded(errors = left_out.merge(failures))
      errors.reject { |file, _| $LOADED_FEATURES.include?(file) }
    end

    ##
    # The error to show when these files can't load: that of one which doesn't wait for another, an edited one if there is
    # any. It can wait for one of the +others+, too.
    #
    def original_error(errors, others = not_loaded(left_out))
      others = others.merge(errors)
      stopped = others.to_h { |file, error| [file, [file, *files_stopped_by(error)]] }
      failed = stopped.each_with_object({}) { |(file, own), found| own.each { |each| (found[each] ||= []) << file } }
      present = dependency_files | failed.keys
      files = errors.keys
      waiting = files.each_with_object({}) do |file, found|
        found[file] = files_missed_by(others[file], failed, present).flat_map { |missed| failed[missed].to_a } - [file]
        files.concat(found[file] - files)
      end
      first = files.select { |file| waiting[file].empty? }
      if first.empty? # some wait for each other, and the others for those
        first = files
        files.size.times { first &= waiting.values_at(*first).flatten }
      end
      others[first.select { |file| edited?(stopped[file]) }.last || first.last]
    end

    # Names all the others once the load of the project fails, not each time that a part of it does.
    def warn_of_others(shown)
      warn_of(not_loaded, shown) unless @loading || loading_files.any?
    end

    ##
    # Names each of these errors but the one that shows, once for the files that have it in common.
    #
    def warn_of(errors, shown = nil)
      told = lambda do |error|
        message = error.message.to_s
        message = message.lines.first.to_s.chomp if error.is_a?(NameError) # Ruby 3.1 adds the line of code that raised it
        "#{message} (#{error.class})"
      end
      others = errors.keys.group_by { |file| told.call(errors[file]) }
      others.delete(told.call(shown)) if shown
      others.each do |text, files|
        more = " and #{files.size - 3} more" if files.size > 3
        logger.warn "Couldn't load #{files.first(3).join(', ')}#{more}: #{text}"
      end
    end

    # Whether one of the files was edited since the last complete load. At a start, none was.
    def edited?(files)
      return false unless @last_load
      files.any? { |file| File.file?(file) && File.mtime(file) != @last_load.times[file] }
    end

    ##
    # The files that may define what the error misses: a constant, in the class that names it or in what that is in, or a
    # method, in a class or the modules it has. That is the file that did in the last load, if it is one that +failed+,
    # else the one of those +present+ with that name. Others can be among them.
    #
    def files_missed_by(error, failed, present)
      return [] unless error.is_a?(NameError)
      receiver = receiver_of(error)
      names = [receiver ? constant_name(receiver).to_s : '']
      if error.name.to_s.match?(/\A[[:upper:]]/)
        modules = names.first.split('::')
        names = modules.size.downto(0).map { |count| [*modules.first(count), error.name].join('::') }
      elsif receiver
        opened = [module_call(receiver, :singleton_class), receiver].flat_map { |mod| module_call(mod, :ancestors) }
        opened = opened.map { |mod| constant_files[constant_name(mod)] }
      end
      known = names.index { |name| constant_files.key?(name) }
      names = names.first(known + 1) if known
      named = [constant_files[names.last]] & failed.keys
      named = names.map { |name| file_named(name, present) }.compact if named.empty?
      [*named, *opened]
    end

    # The one of the files that is named after the class or module, the least nested if there are more.
    def file_named(name, files)
      path = "/#{Inflections.underscore(name)}.rb"
      files.select { |file| file.end_with?(path) }.min_by(&:size)
    end

    # The class or module that misses it, or the class of the object that does, if the error says so.
    def receiver_of(error)
      case receiver = error.receiver
      when ::Module then receiver
      else ::Kernel.instance_method(:class).bind_call(receiver)
      end
    rescue ArgumentError
      nil
    end
  end
end
