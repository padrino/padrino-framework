module Padrino
  ##
  # Padrino simple configuration module
  #
  module Configuration
    ##
    # Plain configuration object backing Padrino.config without depending on OpenStruct.
    #
    class Config
      INSPECT_KEY = :__padrino_config_inspect_key__
      private_constant :INSPECT_KEY

      def initialize(hash = nil)
        @table = {}
        hash&.each_pair { |key, value| @table[key.to_sym] = value }
      end

      def initialize_copy(orig)
        super
        @table = orig.table.dup
      end

      def [](name)
        @table[name.to_sym]
      end

      def []=(name, value)
        raise FrozenError, "can't modify frozen #{self.class}: #{inspect}" if frozen?

        @table[name.to_sym] = value
      end

      def to_h(&block)
        block ? @table.to_h(&block) : @table.dup
      end

      def each_pair(&block)
        return to_enum(__method__) { @table.size } unless block

        @table.each_pair(&block)
        self
      end

      def dig(name, *identifiers)
        key = begin
          name.to_sym
        rescue NoMethodError
          raise TypeError, "#{name} is not a symbol nor a string"
        end
        @table.dig(key, *identifiers)
      end

      def delete_field(name)
        raise FrozenError, "can't modify frozen #{self.class}: #{inspect}" if frozen?

        @table.delete(name.to_sym) { block_given? ? yield : raise(NameError.new("no field '#{name}' in #{self}", name)) }
      end

      def ==(other)
        other.is_a?(Config) && @table == other.table
      end

      def eql?(other)
        other.is_a?(Config) && @table.eql?(other.table)
      end

      def hash
        @table.hash
      end

      def freeze
        @table.freeze
        super
      end

      def inspect
        ids = (Thread.current[INSPECT_KEY] ||= [])
        return "#<#{self.class} ...>" if ids.include?(object_id)

        ids.push(object_id)
        begin
          body = (@table || {}).map { |key, value| "#{key}=#{value.inspect}" }.join(', ')
          body.empty? ? "#<#{self.class}>" : "#<#{self.class} #{body}>"
        ensure
          ids.pop
        end
      end
      alias to_s inspect

      protected

      attr_reader :table

      private

      def method_missing(mid, *args)
        name = mid.to_s
        if name.end_with?('=')
          raise ArgumentError, "wrong number of arguments (given #{args.size}, expected 1)" unless args.size == 1
          raise FrozenError, "can't modify frozen #{self.class}: #{inspect}" if frozen?

          @table[name.chop.to_sym] = args.first
        elsif args.empty?
          @table[mid]
        else
          super
        end
      end

      def respond_to_missing?(mid, include_private = false)
        name = mid.to_s
        key = name.end_with?('=') ? name.chop.to_sym : mid.to_sym
        @table&.key?(key) || super
      end
    end

    ##
    # Returns the configuration structure allowing to get and set its values.
    # Padrino.config is a simple Ruby configuration object with OpenStruct-like accessors.
    #
    # Example:
    #
    #   Padrino.config.value1 = 42
    #   exit if Padrino.config.exiting
    #
    def config
      @config ||= Config.new
    end

    ##
    # Allows to configure different environments differently. Requires a block.
    #
    # Example:
    #
    #   Padrino.configure :development do |config|
    #     config.value2 = 'only development'
    #   end
    #   Padrino.configure :development, :production do |config|
    #     config.value2 = 'both development and production'
    #   end
    #   Padrino.configure do |config|
    #     config.value2 = 'any environment'
    #   end
    #
    def configure(*environments)
      yield(config) if environments.empty? || environments.include?(Padrino.env)
    end
  end
end
