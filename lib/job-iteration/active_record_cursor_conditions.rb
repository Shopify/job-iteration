# frozen_string_literal: true

module JobIteration
  # Builds Arel cursor predicates for ActiveRecordCursor and ActiveRecordBatchEnumerator.
  # @private
  module ActiveRecordCursorConditions
    class << self
      def build(relation, columns, values)
        return [] if values.empty?

        index = values.size - 1
        attribute = arel_attribute(relation, columns[index])
        operator = columns.size == values.size ? :gt : :gteq
        node = build_predicate(attribute, operator, values[index])

        while index > 0
          index -= 1
          attribute = arel_attribute(relation, columns[index])
          value = values[index]
          node = build_predicate(attribute, :gt, value).or(
            build_predicate(attribute, :eq, value).and(node),
          )
        end

        [node]
      end

      private

      def arel_attribute(relation, column)
        return column if column.is_a?(Arel::Attributes::Attribute)

        table_part, dot, column_part = column.to_s.rpartition(".")
        if dot.empty?
          column_name = column_part.delete('`"')
          return relation.arel_table[column_name]
        end

        table_name = table_part.delete('`"')
        column_name = column_part.delete('`"')
        base_table = relation.table_name

        if table_name == base_table || table_name.end_with?(".#{base_table}")
          relation.arel_table[column_name]
        else
          relation.predicate_builder.resolve_arel_attribute(table_name, column_name)
        end
      end

      def build_predicate(attribute, operator, value)
        type = attribute.able_to_type_cast? ? attribute.type_caster : nil
        if type
          out_of_range = nil
          unless type.serializable?(value) { |cast_value| out_of_range = cast_value }
            return out_of_range_predicate(attribute, operator, out_of_range)
          end
        end

        # A saved timestamp already has the cursor's precision and time zone.
        # Parsing it again in Active Record's default time zone can change it.
        if type&.type == :datetime && value.is_a?(String)
          value = Arel::Nodes::Quoted.new(value)
        end

        attribute.public_send(operator, value)
      end

      def out_of_range_predicate(attribute, operator, cast_value)
        case operator
        when :eq
          attribute.in([])
        when :gt, :gteq
          if cast_value.respond_to?(:<) && cast_value < 0
            attribute.not_in([])
          else
            attribute.in([])
          end
        end
      end
    end
  end
end
