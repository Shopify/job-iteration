# frozen_string_literal: true

require_relative "active_record_cursor"
module JobIteration
  # Builds Enumerator based on ActiveRecord Relation. Supports enumerating on rows and batches.
  # @see EnumeratorBuilder
  class ActiveRecordEnumerator
    SQL_DATETIME_WITH_NSEC = "%Y-%m-%d %H:%M:%S.%N"

    def initialize(
      relation,
      columns: nil,
      batch_size: 100,
      timezone: nil,
      cursor: nil,
      instance: nil,
      instances: nil,
      around_query: nil
    )
      @relation = relation
      @batch_size = batch_size
      @timezone = timezone
      @around_query = around_query
      @columns = ActiveRecordCursorColumns.resolve(relation, columns)
      @cursor = cursor
      @instance = instance
      @instances = instances
    end

    def records
      enumerate do |yielder, batch, cursor|
        batch.each do |record|
          yielder.yield(record, cursor_value(cursor, record))
        end
      end
    end

    def batches
      enumerate do |yielder, batch, cursor|
        yielder.yield(batch, cursor_value(cursor, batch.last))
      end
    end

    def size
      full_size = execute_query { @relation.count(:all) }
      @instances.present? ? full_size / @instances : full_size
    end

    private

    def enumerate
      Enumerator.new(method(:size)) do |yielder|
        cursor = finder_cursor
        while (records = instrument_next_batch(cursor))
          yield yielder, records, cursor if records.any?
        end
      end
    end

    def execute_query(&query)
      return query.call unless @around_query

      @around_query.call(&query)
    end

    def instrument_next_batch(cursor)
      ActiveSupport::Notifications.instrument("active_record_cursor.iteration") do
        cursor.next_batch(@batch_size)
      end
    end

    def cursor_value(cursor, record)
      positions = cursor.values_from_record(record).map { |value| column_value(value) }
      return positions.first if positions.size == 1

      positions
    end

    def finder_cursor
      JobIteration::ActiveRecordCursor.new(
        @relation,
        @columns,
        @cursor,
        @instance,
        @instances,
        around_query: @around_query,
      )
    end

    def column_value(value)
      case value
      when Time
        value = value.in_time_zone(@timezone) unless @timezone.nil?
        value.strftime(SQL_DATETIME_WITH_NSEC)
      when Date
        value.iso8601
      else
        value
      end
    end
  end
end
