Sequel::Model.raise_on_save_failure = false # Do not throw exceptions on failure
# test: false connects on first use, so rake sq:create can run before the database exists.
Sequel::Model.db = case Padrino.env
  when :development then Sequel.connect("sqlite://db/legacy_development.db", loggers: [logger], test: false)
  when :production  then Sequel.connect("sqlite://db/legacy_production.db",  loggers: [logger], test: false)
  when :test        then Sequel.connect("sqlite://db/legacy_test.db",        loggers: [logger], test: false)
end
