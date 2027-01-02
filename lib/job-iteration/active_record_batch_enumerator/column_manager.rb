# frozen_string_literal: true

require_relative "../active_record_cursor_columns"

module JobIteration
  class ActiveRecordBatchEnumerator
    # Utility class for the batch enumerator that manages the columns that need
    # to be plucked. It ensures primary key columns are plucked so that records
    # in the batch can be queried for efficiently.
    #
    # @see ActiveRecordBatchEnumerator
    class ColumnManager
      # @param relation [ActiveRecord::Relation] - relation to manage columns for
      # @param columns [Array<String, Symbol, Arel::Attributes::Attribute>, nil] cursor columns
      def initialize(relation:, columns:)
        @primary_key = Array(relation.primary_key)
        @columns = ActiveRecordCursorColumns.resolve(relation, columns)

        # A joined table can have the same column name as the primary key.
        # Compare the complete attributes when deciding which keys to append.
        keys = @primary_key.map { |key| relation.arel_table[key] }
        missing = keys - @columns
        @pluck_columns = @columns + missing
        @missing_pkey_count = missing.size
        @primary_key_indices = keys.map { |key| @pluck_columns.index(key) }
      end

      # @return [Array<Arel::Attributes::Attribute>] the cursor columns, in order
      attr_reader :columns

      # @return [Array<String>]
      #   The list of primary key columns for the relation. These columns are
      #   not qualified with the table name.
      attr_reader :primary_key

      # @return [Array<Arel::Attributes::Attribute>]
      #   The full set of columns to be plucked from the relation. This is a
      #   superset of `columns` and is guaranteed to contain all of the primary
      #   key columns on the relation.
      attr_reader :pluck_columns

      # @param column_values [Array<Array>]
      #   List of rows where each row contains values as determined by
      #   `pluck_columns`.
      #
      # @return [Array<Array>]
      #   List where each item contains the primary key column values for the
      #   corresponding row. Values are guaranteed to be in the same order as
      #   the columns are listed in `primary_key`.
      def pkey_values(column_values)
        column_values.map { |values| values.values_at(*@primary_key_indices) }
      end

      # @param cursor [Array]
      #   A list of values for a single row, as determined by `pluck_columns`.
      #
      # @return [Array]
      #   The same values that were passed in, minus any primary key column
      #   values that do not appear in `columns`.
      def remove_missing_pkey_values(cursor)
        cursor.pop(@missing_pkey_count)
        cursor
      end
    end
  end
end
