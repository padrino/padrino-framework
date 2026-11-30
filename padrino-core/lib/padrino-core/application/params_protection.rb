module Padrino
  ##
  # Padrino application module providing means for mass-assignment protection.
  #
  module ParamsProtection
    # The type a route's params: list gives each parameter its with: and parent: options capture:
    # kept when the path gives it in that request, dropped otherwise (Routing#path_capture_params).
    PATH_CAPTURE = Object.new.freeze

    class << self
      def registered(app)
        included(app)
      end

      def included(base)
        base.send(:include, InstanceMethods)
        base.extend(ClassMethods)
      end

      # Tells whether a Hash for a nested list is a collection of records rather
      # than one record: the list names none of its keys. A collection's records
      # are its Hash entries under index keys, as form builders write them
      # (persons[0][name]=...); its other entries are dropped.
      #
      # @api private
      def collection?(value, allowed_params)
        value.each_key.none? { |key| allowed_params.key?(key.to_s) }
      end

      # @api private
      def index?(key)
        key.to_s.b.match?(/\A[0-9]+\z/)
      end
    end

    module ClassMethods
      ##
      # Implements filtering of url query params. Can prevent mass-assignment.
      #
      # @example
      #   post :update, params: [:name, :email]
      #   post :update, params: [:name, { id: Integer }]
      #   post :update, params: [{ name: proc { |v| v.reverse } }]
      #   post :update, params: [:name, { parent: [:name, :position] }]
      #   post :update, params: [{ tags: [] }]             # an array of plain values
      #   post :update, params: [{ users: [:name, :age] }] # an array or collection of hashes
      #   post :update, params: false
      #   post :update, params: true
      # @example
      #   params :name, :email, password: proc { |v| v.reverse }
      #   post :update
      # @example
      #   App.controller :accounts, params: [:name, :position] do
      #     post :create
      #     post :update, with: [:id], params: [:name, :position, :addition]
      #     get :show, with: :id, params: false
      #     get :search, params: true
      #
      #     # A controller block nested in this one uses the same list unless it
      #     # gives its own +params:+.
      #   end
      #
      # A route's or controller's +params:+ list keeps each parameter the route's
      # +with:+ and +parent:+ options capture, when the path gives it
      # in that request (an optional part the path leaves out gives none, and a
      # query or body value under its name is dropped), unless the list gives it
      # a type of its own. Other captures, such as those in a +map:+ or the
      # format, are kept only when listed. The list is checked after the route's
      # other conditions; a +params+ call of its own before a route still runs
      # where it is written. A route block's argument for an optional capture the
      # path leaves out can still take a query value under its name.
      #
      def params(*allowed_params)
        allowed_params = prepare_allowed_params(allowed_params)
        captures = allowed_params.select { |_, type| type.equal?(PATH_CAPTURE) }.keys.freeze
        condition do
          @original_params = Utils.deep_dup(params)
          allowed = captures.empty? ? allowed_params : allowed_params.merge(path_capture_types(captures))
          filtered = false
          begin
            filter_params!(params, allowed)
            filtered = true
          ensure
            # A filter that stops partway (a proc that raises) leaves error handlers no unfiltered values.
            params.clear unless filtered
          end
        end
      end

      private

      def prepare_allowed_params(allowed_params)
        param_filter = {}
        allowed_params.each do |key, value|
          if key.is_a?(Hash) && !value
            param_filter.update(prepare_allowed_params(key))
          elsif value.is_a?(Hash) || value.is_a?(Array)
            param_filter[key.to_s] = prepare_allowed_params(value)
          else
            param_filter[key.to_s] = value == false ? false : (value || true)
          end
        end
        param_filter.freeze
      end
    end

    module InstanceMethods
      ##
      # Filters a hash of parameters leaving only allowed ones and possibly
      # typecasting and processing the others.
      #
      # @param [Hash] params
      #   Parameters to filter.
      #   Warning: this hash will be changed by deleting or replacing its values.
      # @param [Hash] allowed_params
      #   A hash of allowed keys and value classes or processing procs. An
      #   Integer entry converts a String (an empty one to nil), keeps an
      #   Integer, keeps nil (a key sent without a value) and drops any other
      #   value. A String entry keeps a String and drops any other value. A proc
      #   is called with the value as sent, an Array or a Hash included, and its
      #   result replaces the value. A non-empty nested list takes a Hash or an
      #   Array and drops any other value: a Hash whose keys the list doesn't
      #   name is a collection, whose Hash entries under number keys (as in
      #   persons[0][name]) are records, each filtered by the list, and whose
      #   other entries are dropped; any other Hash is one record, filtered by
      #   the list; an Array keeps its Hash entries, each filtered by the list.
      #   An empty nested list takes an Array and keeps its plain values (no
      #   Hash or Array entries), dropping any other value. A Hash or an Array
      #   dropped for a key the list names is emptied in place too.
      #
      # @example
      #   filter_params!( { 'a' => '1', 'b' => 'abc', 'd' => 'drop' },
      #                   { 'a' => Integer, 'b' => true } )
      #   # => { 'a' => 1, 'b' => 'abc' }
      #   filter_params!( { 'id' => '', 'child' => { 'name' => 'manny' } },
      #                   { 'id' => Integer, 'child' => { 'name' => proc{ |v| v.camelize } } } )
      #   # => { 'id' => nil, 'child' => { 'name' => 'Manny' } }
      #   filter_params!( { 'a' => ['1', '2', '3'] },
      #                   { 'a' => true } )
      #   # => { 'a' => ['1', '2', '3'] }
      #   filter_params!( { 'persons' => { '0' => { 'name' => 'manny', 'age' => '50' }, '1' => { 'name' => 'richard', 'age' => '50' } } },
      #                   { 'persons' => { 'name' => true } } )
      #   # => { 'persons' => { '0' => { 'name' => 'manny' }, '1' => { 'name' => 'richard' } } }
      #
      def filter_params!(params, allowed_params)
        params.each do |key, value|
          type = allowed_params[key]
          if type.is_a?(Hash) && value.is_a?(Array)
            filter_array_param(value, type)
            next
          end
          if type.is_a?(Hash) && !type.empty? && value.is_a?(Hash)
            if ParamsProtection.collection?(value, type)
              value.keep_if { |index, record| ParamsProtection.index?(index) && record.is_a?(Hash) }
              value.each_value { |record| filter_params!(record, type) }
            else
              params[key] = filter_params!(value, type)
            end
          elsif type == Integer && (value.nil? || value.is_a?(String) || value.is_a?(Integer))
            params[key] = value.to_s.empty? ? nil : value.to_i
          elsif type.is_a?(Proc)
            params[key] = type.call(value)
          elsif type == true || (type == String && value.is_a?(String))
            # Kept as sent.
          else
            params.delete(key)
            # A dropped Hash or Array of a key the list names (a capture the path didn't give included) is
            # emptied too, so a reference to it taken earlier (in a before filter) sees it filtered. An
            # unlisted key's value is only removed: a before filter may keep it on purpose.
            value.clear if !type.nil? && (value.is_a?(Hash) || value.is_a?(Array))
          end
        end
      end

      ##
      # Returns the original unfiltered query parameters hash.
      #
      def original_params
        @original_params || params
      end

      private

      # Types each of +names+, captures of the route's with: and parent: options, to be kept when
      # the path the route matched gives it in this request, and dropped otherwise: a capture in an
      # optional part the path left out is nil there, even when the query or body sends a value under
      # its name.
      def path_capture_types(names)
        path_params = @route.params_for(@_route_path)
        names.to_h { |name| [name, !path_params[name].nil?] }
      end

      # Filters in place, so a reference to the array taken earlier sees the result too.
      def filter_array_param(values, allowed_params)
        if allowed_params.empty?
          values.reject! { |value| value.is_a?(Hash) || value.is_a?(Array) }
        else
          values.select! { |value| value.is_a?(Hash) }
          values.each { |value| filter_params!(value, allowed_params) }
        end
      end
    end
  end
end
