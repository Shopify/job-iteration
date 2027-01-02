# frozen_string_literal: true

module JobIteration
  # Builds Arel cursor predicates for ActiveRecordCursor and ActiveRecordBatchEnumerator.
  # @private
  module ActiveRecordCursorConditions
    class << self
      def build(columns, values)
        return [] if values.empty?

        index = values.size - 1
        attribute = columns[index]
        operator = columns.size == values.size ? :gt : :gteq
        node = build_predicate(attribute, operator, values[index])

        while index > 0
          index -= 1
          attribute = columns[index]
          value = values[index]
          node = build_predicate(attribute, :gt, value).or(
            build_predicate(attribute, :eq, value).and(node),
          )
        end

        [node]
      end

      private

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
