if PadrinoTasks.load?(:mongoid, defined?(Mongoid))
  require 'mongoid'

  namespace :mi do
    if Mongoid::VERSION =~ /^[012]\./
      # Mongoid 2 API
      def mongoid_collections
        Mongoid.master.collections
      end

      def mongoid_collection(name)
        Mongoid.master.collection(name)
      end

      def mongoid_new_collection(collection, name)
        collection.db.collection(name)
      end

      def enum_mongoid_documents(collection, &block)
        collection.find({}, timeout: false, sort: '_id') do |cursor|
          cursor.each(&block)
        end
      end

      def insert_mongoid_document(collection, doc)
        collection.insert(doc, safe: true)
      end

      def rename_mongoid_collection(collection, new_name)
        collection.rename(new_name)
      end
    elsif Mongoid::VERSION =~ /^[34]\./ && !Mongoid.respond_to?(:default_client)
      # Mongoid 3/4 (Moped) API
      def mongoid_collections
        Mongoid.default_session.collections
      end

      def mongoid_collection(name)
        Mongoid.default_session[name]
      end

      def mongoid_new_collection(_collection, name)
        Mongoid.default_session[name]
      end

      def enum_mongoid_documents(collection, &block)
        collection.find.sort(_id: 1).each(&block)
      end

      def insert_mongoid_document(collection, doc)
        collection.insert(doc)
      end

      def rename_mongoid_collection(collection, new_name)
        db_name = collection.database.name
        collection.database.session.with(database: :admin) do |admin|
          admin.command(
            renameCollection: "#{db_name}.#{collection.name}",
            to: "#{db_name}.#{new_name}",
            dropTarget: true
          )
        end
      end
    else
      # Mongoid 5+ (Mongo::Client) API
      def mongoid_collections
        Mongoid.default_client.collections
      end

      def mongoid_collection(name)
        Mongoid.default_client[name]
      end

      def mongoid_new_collection(_collection, name)
        Mongoid.default_client[name]
      end

      def enum_mongoid_documents(collection, &block)
        collection.find.sort(_id: 1).each(&block)
      end

      def insert_mongoid_document(collection, doc)
        collection.insert_one(doc)
      end

      def rename_mongoid_collection(collection, new_name)
        db_name = collection.database.name
        collection.client.use(:admin).command(
          renameCollection: "#{db_name}.#{collection.name}",
          to: "#{db_name}.#{new_name}",
          dropTarget: true
        )
      end
    end

    desc 'Drops all the collections for the database for the current Padrino.env'
    task drop: :environment do
      mongoid_collections.reject { |c| c.name =~ /system/ }.each(&:drop)
    end

    # Helper to retrieve a list of models.
    def get_mongoid_models
      documents = []
      Dir['{app,.}/models/**/*.rb'].sort.each do |file|
        model_path = file[0..-4].split('/')[2..]

        begin
          klass = model_path.map(&:classify).join('::').constantize
          documents << klass if klass.ancestors.include?(Mongoid::Document) && !klass.embedded
        rescue StandardError
          # Just for non-mongoid objects that don't have the embedded
          # attribute at the class level.
        end
      end

      documents
    end

    desc 'Create the indexes defined on your mongoid models'
    task create_indexes: :environment do
      if defined?(Mongoid::Tasks::Database)
        Mongoid::Tasks::Database.create_indexes
      else
        get_mongoid_models.each(&:create_indexes)
      end
    end

    def convert_ids(obj)
      if obj.is_a?(String) && obj =~ /^[a-f0-9]{24}$/
        if defined?(Moped::BSON)
          Moped::BSON::ObjectId.from_string(obj)
        elsif BSON::ObjectId.respond_to?(:from_string)
          BSON::ObjectId.from_string(obj)
        else
          BSON::ObjectId(obj)
        end
      elsif obj.is_a?(Array)
        obj.map do |v|
          convert_ids(v)
        end
      elsif obj.is_a?(Hash)
        obj.each do |k, v|
          obj[k] = convert_ids(v)
        end
      else
        obj
      end
    end

    def collection_names
      @collection_names ||= get_mongoid_models.map { |d| d.collection.name }.uniq
    end

    desc 'Convert string objectids in mongo database to ObjectID type'
    task objectid_convert: :environment do
      collection_names.each do |collection_name|
        puts "Converting #{collection_name} to use ObjectIDs"

        # Get old collection.
        collection = mongoid_collection(collection_name)

        # Get new collection (a clean one).
        mongoid_collection("#{collection_name}_new").drop
        new_collection = mongoid_new_collection(collection, "#{collection_name}_new")

        # Convert collection documents.
        enum_mongoid_documents(collection) do |doc|
          new_doc = convert_ids(doc)
          insert_mongoid_document(new_collection, new_doc)
        end

        puts "Done! Converted collection is in #{new_collection.name}\n\n"
      end

      # No errors. great! now rename _new to collection_name.
      collection_names.each do |collection_name|
        collection = mongoid_collection(collection_name)
        new_collection = mongoid_new_collection(collection, "#{collection_name}_new")

        # Swap collection to _old.
        puts "Moving #{collection.name} to #{collection_name}_old"
        mongoid_new_collection(collection, "#{collection_name}_old").drop

        begin
          rename_mongoid_collection(collection, "#{collection_name}_old")
        rescue StandardError => e
          puts "Unable to rename database #{collection_name} to #{collection_name}_old"
          puts "reason: #{e.message}\n\n"
        end

        # Swap _new to collection.
        puts "Moving #{new_collection.name} to #{collection_name}\n\n"

        begin
          rename_mongoid_collection(new_collection, collection_name)
        rescue StandardError => e
          puts "Unable to rename database #{new_collection.name} to #{collection_name}"
          puts "reason: #{e.message}\n\n"
        end
      end

      puts 'DONE! Run `padrino rake mi:cleanup_old_collections` to remove old collections'
    end

    desc 'Clean up old collections backed up by objectid_convert'
    task cleanup_old_collections: :environment do
      collection_names.each do |collection_name|
        collection = mongoid_collection(collection_name)
        mongoid_new_collection(collection, "#{collection.name}_old").drop
      end
    end

    desc 'Generates .yml files for I18n translations'
    task translate: :environment do
      models = Dir["#{Padrino.root}/{app,}/models/**/*.rb"].map { |m| File.basename(m, '.rb') }

      models.each do |m|
        # Get the model class.
        klass = m.camelize.constantize

        # Avoid non Mongoid models.
        next unless klass.ancestors.include?(Mongoid::Document)

        # Init the processing.
        print "Processing #{m.humanize}: "
        FileUtils.mkdir_p("#{Padrino.root}/app/locale/models/#{m}")
        langs = Array(I18n.locale)

        # Create models for it and en locales.
        langs.each do |lang|
          filename   = "#{Padrino.root}/app/locale/models/#{m}/#{lang}.yml"
          columns    = klass.fields.values.map(&:name).reject { |name| name =~ /id/i }
          # If the lang file already exist we need to check it.
          if File.exist?(filename)
            locale = File.open(filename).read
            columns.each do |c|
              locale += "\n        #{c}: #{c.humanize}" unless locale.include?("#{c}:")
            end
          else
            locale = +<<~YAML
              #{lang}:
                models:
                  #{m}:
                    name: #{klass.model_name.human}
                    attributes:
            YAML

            columns.each { |c| locale += "        #{c}: #{c.humanize}\n" }
            locale.chomp!
          end

          $stdout.flush
          File.open(filename, 'w') { |f| f.puts locale }
        end
        puts
      end
    end
  end

  task 'db:drop' => 'mi:drop'
end
