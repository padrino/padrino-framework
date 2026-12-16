class UntrackedCallerKept
end
Padrino.require_dependencies(File.expand_path('a.rb', __dir__), File.expand_path('b.rb', __dir__), app: true)
