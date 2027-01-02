# frozen_string_literal: true

require_relative "active_record_cursor_columns"
require_relative "active_record_cursor_conditions"

module JobIteration
  # Curious about how this works from the SQL perspective?
  # Check "Pagination Done the Right way": https://bit.ly/2Rq7iPF
  class ActiveRecordCursor # @private
    include Comparable

    attr_reader :position
    attr_accessor :reached_end

    class ConditionNotSupportedError < ArgumentError
      def initialize
        super(
          "The relation cannot use ORDER BY or LIMIT due to the way how iteration with a cursor is designed. " \
            "You can use other ways to limit the number of rows, e.g. a WHERE condition on the primary key column."
        )
      end
    end

    def initialize(relation, columns, position, instance, instances, around_query: nil)
      @around_query = around_query
      @columns = ActiveRecordCursorColumns.resolve(relation, columns)
      self.position = Array.wrap(position)

      if relation.arel.orders.present? || relation.arel.taken.present?
        raise ConditionNotSupportedError
      end

      @base_relation = relation.reorder(*@columns)
      @joined_aliases = {}
      @columns.each_with_index do |column, index|
        next if column.relation == relation.arel_table

        # Select joined cursor values separately so comments.id cannot overwrite products.id.
        @base_relation = @base_relation.select(relation.arel_table[Arel.star]) if @base_relation.select_values.empty?
        name = "__job_iteration_cursor_#{index}"
        @joined_aliases[column] = name
        @base_relation = @base_relation.select(column.as(name))
      end

      if instances.present?
        pk = relation.primary_key
        unless pk.is_a?(String) && relation.klass.column_for_attribute(pk).type == :integer
          raise ArgumentError, "Parallel iteration requires a single integer primary key. " \
            "For more complex cases, use the enumerator_builder.parallel primitive directly."
        end

        @base_relation = @base_relation.where("#{relation.table_name}.#{pk} % ? = ?", instances, instance)
      end

      @reached_end = false
    end

    def <=>(other)
      if reached_end != other.reached_end
        reached_end ? 1 : -1
      else
        position <=> other.position
      end
    end

    def position=(position)
      raise "Cursor position cannot contain nil values" if position.any?(&:nil?)

      @position = position
    end

    def update_from_record(record)
      self.position = values_from_record(record)
    end

    def values_from_record(record)
      @columns.map do |column|
        if (name = @joined_aliases[column])
          value = record.read_attribute_before_type_cast(name)
          column.able_to_type_cast? ? column.type_caster.deserialize(value) : value
        else
          record.read_attribute(column.name)
        end
      end
    end

    def next_batch(batch_size)
      return if @reached_end

      relation = @base_relation.limit(batch_size)

      if (conditions = self.conditions).any?
        relation = relation.where(*conditions)
      end

      records = execute_query do
        relation.uncached do
          relation.to_a
        end
      end

      update_from_record(records.last) unless records.empty?
      @reached_end = records.size < batch_size

      records.empty? ? nil : records
    end

    private

    def execute_query(&query)
      return query.call unless @around_query

      @around_query.call(&query)
    end

    protected

    def conditions
      ActiveRecordCursorConditions.build(@columns, @position)
    end
  end
end
