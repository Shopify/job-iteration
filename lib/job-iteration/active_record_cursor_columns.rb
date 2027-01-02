# frozen_string_literal: true

module JobIteration
  # @private
  module ActiveRecordCursorColumns
    class << self
      def resolve(relation, columns)
        columns = if columns.nil?
          Array(relation.primary_key).map { |key| relation.arel_table[key] }
        else
          Array.wrap(columns)
        end
        raise ArgumentError, "Must specify at least one column" if columns.empty?
        return columns if columns.all? { |column| column.is_a?(Arel::Attributes::Attribute) }

        legacy = false
        attributes = columns.map do |column|
          next column if column.is_a?(Arel::Attributes::Attribute)

          name = column.to_s
          if name.include?(".")
            legacy = true
            parse_legacy_column(relation, name)
          elsif relation.joins_values.present?
            raise ArgumentError, "You need to specify fully-qualified columns if you join a table"
          else
            relation.arel_table[name]
          end
        end

        if legacy
          JobIteration::Deprecation.warn(
            "Table-qualified cursor column strings are deprecated. " \
              'Use Arel attributes such as Product.arel_table[:id] instead of "products.id".',
            caller_locations(1).drop_while { |location| location.path.start_with?(__dir__) },
          )
        end
        attributes
      end

      private

      def parse_legacy_column(relation, name)
        table, _, column = name.delete('`"').rpartition(".")
        if table == relation.table_name || table.end_with?(".#{relation.table_name}")
          relation.arel_table[column]
        else
          relation.predicate_builder.resolve_arel_attribute(table, column)
        end
      end
    end
  end
end
