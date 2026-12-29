module Padrino
  ##
  # When files can't load, one error shows. Some of them only wait for another one, so theirs isn't the one to repair.
  #
  module Reloader
    private

    ##
    # The error to show when these files can't load: that of one which doesn't wait for another, an edited one if there is
    # any. It can wait for one of those +ahead+, which weren't tried yet, or for one that a reload left out.
    #
    def original_error(errors, ahead = [])
      others = still_left_out.merge(errors)
      stopped = (others.keys | ahead).to_h { |file| [file, [file, *(files_stopped_by(others[file]) if others[file])]] }
      failed = stopped.each_with_object({}) { |(file, own), found| own.each { |each| (found[each] ||= []) << file } }
      present = dependency_files | failed.keys
      files = errors.keys
      waiting = files.each_with_object({}) do |file, found|
        found[file] = files_missed_by(others[file], failed, present).flat_map { |missed| failed[missed].to_a } - [file]
        files.concat(found[file] - files)
      end
      files &= others.keys
      first = files.select { |file| waiting[file].empty? }
      if first.empty? # some wait for each other, and the others for those
        first = files
        files.size.times { first &= waiting.values_at(*first).flatten }
      end
      others[first.select { |file| edited?(stopped[file]) }.last || first.last]
    end

    ##
    # Names each of these errors but the one that shows, once for the files that have it in common.
    #
    def warn_of(errors, shown = nil)
      return if loading_files.any? # the one that loads them fails, too
      told = ->(error) { "#{error.message} (#{error.class})" }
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
    # else the one of those +present+ with that name.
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
        opened = opened.map { |mod| constant_files[constant_name(mod)] }.select { |file| failed.key?(file) }
      end
      known = names.index { |name| constant_files.key?(name) }
      return [constant_files[names[known]], *opened] if known && failed.key?(constant_files[names[known]])
      names = names.first(known + 1) if known
      named = names.map do |name|
        path = "/#{Inflections.underscore(name)}.rb"
        present.select { |file| file.end_with?(path) }.min_by(&:size)
      end
      [*named.compact, *opened]
    end

    # The class or module that misses it, or the class of the object that does, if the error says so.
    def receiver_of(error)
      error.message # Ruby words it by then, and what a singleton class adds would change that
      case receiver = error.receiver
      when ::Module then receiver
      else ::Kernel.instance_method(:class).bind_call(receiver)
      end
    rescue ArgumentError
      nil
    end
  end
end
